`timescale 1ns/1ps

// ============================================================================
// Self-checking testbench for resnet56_full_system
//
//   Stem -> 27 residual blocks (layer1/2/3) -> GAP -> FC -> 10 logits
//
// Data comes from the files written by export_full_system_data.py
// (directory given by +DATA=<dir>, default "full_system").
//
// Checks performed (all bit-exact against the Python integer reference):
//   1. Stem output (INT8, NCHW) in activation bank 0.
//   2. Output feature map of every residual block, read directly from the
//      DUT activation buffer when the block finishes (S_NEXT_BLOCK).
//   3. GAP output buffer (64 x INT8) that feeds the FC layer.
//   4. The 10 INT32 logits and the predicted class.
//
// Plusargs:
//   +DATA=<dir>          data directory                  (default full_system)
//   +STOP_BLOCK=<n>      finish after block n passes     (default 26 = full net)
//                        (use e.g. +STOP_BLOCK=0 for a quick first run)
//   +NUM_IMAGES=<n>      images to run                   (default 5)
//   +FIRST_IMAGE=<n>     first image index               (default 0)
//   +STOP_ON_FAIL=<0|1>  abort at first failing check    (default 1)
//   +MAX_CYCLES=<n>      watchdog                        (default 1000000000)
//
// NOTE: one full inference is roughly 2e8 clock cycles with this serial
// controller. Start with +STOP_BLOCK=0, then 8 (layer1), 17 (layer2), 26.
// ============================================================================

module tb_resnet56_full_system;

    // ------------------------------------------------------------------
    // Configuration
    // ------------------------------------------------------------------
    localparam integer ENGINE_ADDR_WIDTH = 32;
    localparam integer FM_ADDR_WIDTH     = 17;
    localparam integer NUM_BLOCKS        = 27;
    localparam integer MAX_IMAGES        = 5;      // images stored in the export

    localparam integer IMG_WORDS   = 3 * 32 * 32;      // 3072
    localparam integer STEM_WORDS  = 16 * 32 * 32;     // 16384
    localparam integer BLK_WORDS   = 9 * 16384 + 9 * 8192 + 9 * 4096;  // 258048

    // ---- layer geometry (block index 0..26) ----
    function automatic integer cin_of(input integer b);
        if (b < 9)       cin_of = 16;
        else if (b < 18) cin_of = (b == 9)  ? 16 : 32;
        else             cin_of = (b == 18) ? 32 : 64;
    endfunction

    function automatic integer cout_of(input integer b);
        if (b < 9)       cout_of = 16;
        else if (b < 18) cout_of = 32;
        else             cout_of = 64;
    endfunction

    function automatic integer chunks1_of(input integer b);
        chunks1_of = (cin_of(b) * 9 + 31) / 32;
    endfunction

    function automatic integer chunks2_of(input integer b);
        chunks2_of = (cout_of(b) * 9 + 31) / 32;
    endfunction

    function automatic integer w1_size(input integer b);
        w1_size = cout_of(b) * chunks1_of(b) * 16;
    endfunction

    function automatic integer w2_size(input integer b);
        w2_size = cout_of(b) * chunks2_of(b) * 16;
    endfunction

    // Engine 0 : stem (256 words) then conv1 of block 0..26
    function automatic integer w1_base(input integer b);
        integer i;
        begin
            w1_base = 256;
            for (i = 0; i < b; i = i + 1) w1_base = w1_base + w1_size(i);
        end
    endfunction

    // Engine 1 : conv2 of block 0..26
    function automatic integer w2_base(input integer b);
        integer i;
        begin
            w2_base = 0;
            for (i = 0; i < b; i = i + 1) w2_base = w2_base + w2_size(i);
        end
    endfunction

    // Engine 2 : projection layer2.0 (32 oc) @0, layer3.0 (64 oc) @512
    localparam integer PROJ0_BASE = 0;
    localparam integer PROJ1_BASE = 32 * 1 * 16;

    localparam integer W0_TOTAL = w1_base(NUM_BLOCKS);
    localparam integer W1_TOTAL = w2_base(NUM_BLOCKS);
    localparam integer W2_TOTAL = 32 * 16 + 64 * 16;

    // Bias layout (must match blk_bias_base in the DUT)
    localparam integer B0_TOTAL = 16 + 1008;   // stem + conv1 biases
    localparam integer B1_TOTAL = 1008;        // conv2 biases
    localparam integer B2_TOTAL = 96;          // 32 + 64

    function automatic integer bias_base_of(input integer b);
        if (b <= 9)       bias_base_of = b * 16;
        else if (b <= 18) bias_base_of = 144 + (b - 9) * 32;
        else              bias_base_of = 432 + (b - 18) * 64;
    endfunction

    // ------------------------------------------------------------------
    // Clock / reset
    // ------------------------------------------------------------------
    logic clk;
    logic rst_n;
    logic start;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // ------------------------------------------------------------------
    // DUT ports
    // ------------------------------------------------------------------
    logic                         img_we;
    logic [FM_ADDR_WIDTH-1:0]     img_waddr;
    logic signed [7:0]            img_wdata;

    logic                         weight_we      [0:2];
    logic [ENGINE_ADDR_WIDTH-1:0] weight_wr_addr [0:2];
    logic [7:0]                   weight_wr_data [0:2];

    logic                         index_we       [0:2];
    logic [ENGINE_ADDR_WIDTH-1:0] index_wr_addr  [0:2];
    logic [2:0]                   index_wr_data  [0:2];

    logic                         bias_we        [0:2];
    logic [15:0]                  bias_wr_addr   [0:2];
    logic signed [31:0]           bias_wr_data   [0:2];

    logic [ENGINE_ADDR_WIDTH-1:0] stem_weight_base;
    logic [ENGINE_ADDR_WIDTH-1:0] stem_index_base;
    logic [31:0]                  stem_mult [0:15];

    logic [ENGINE_ADDR_WIDTH-1:0] block_conv1_weight_base [0:26];
    logic [ENGINE_ADDR_WIDTH-1:0] block_conv1_index_base  [0:26];
    logic [31:0]                  block_conv1_mult        [0:26][0:63];

    logic [ENGINE_ADDR_WIDTH-1:0] block_conv2_weight_base [0:26];
    logic [ENGINE_ADDR_WIDTH-1:0] block_conv2_index_base  [0:26];
    logic [31:0]                  block_main_mult         [0:26][0:63];

    logic [ENGINE_ADDR_WIDTH-1:0] proj_weight_base [0:1];
    logic [ENGINE_ADDR_WIDTH-1:0] proj_index_base  [0:1];
    logic [31:0]                  proj_shortcut_mult [0:1][0:63];
    logic [31:0]                  proj_in_mult       [0:1];

    logic [31:0]                  block_id_shortcut_mult [0:26];
    logic [31:0]                  block_in_requant_mult  [0:26];
    logic                         block_in_requant_en    [0:26];

    logic [31:0]                  gap_mult;
    logic                         fc_weight_we;
    logic [8:0]                   fc_weight_waddr;
    logic signed [7:0]            fc_weight_wdata;
    logic                         fc_index_we;
    logic [8:0]                   fc_index_waddr;
    logic [2:0]                   fc_index_wdata;
    logic                         fc_bias_we;
    logic [3:0]                   fc_bias_waddr;
    logic signed [31:0]           fc_bias_wdata;

    logic signed [31:0]           logits_out [0:9];
    logic [3:0]                   predicted_class;

    logic busy, done, error;

    // ------------------------------------------------------------------
    // DUT
    // ------------------------------------------------------------------
    resnet56_full_system #(
        .ENGINE_ADDR_WIDTH(ENGINE_ADDR_WIDTH),
        .FM_ADDR_WIDTH(FM_ADDR_WIDTH),
        .VECTOR_DEPTH(262144),
        .WEIGHT_DEPTH(262144),
        .INDEX_DEPTH(262144),
        .BIAS_DEPTH(2048),
        .OUTPUT_DEPTH(81920),
        .FM_DEPTH(131072)
    ) dut (
        .clk(clk), .rst_n(rst_n), .start(start),

        .img_we(img_we), .img_waddr(img_waddr), .img_wdata(img_wdata),

        .weight_we(weight_we), .weight_wr_addr(weight_wr_addr), .weight_wr_data(weight_wr_data),
        .index_we(index_we),   .index_wr_addr(index_wr_addr),   .index_wr_data(index_wr_data),
        .bias_we(bias_we),     .bias_wr_addr(bias_wr_addr),     .bias_wr_data(bias_wr_data),

        .stem_weight_base(stem_weight_base),
        .stem_index_base(stem_index_base),
        .stem_mult(stem_mult),

        .block_conv1_weight_base(block_conv1_weight_base),
        .block_conv1_index_base(block_conv1_index_base),
        .block_conv1_mult(block_conv1_mult),

        .block_conv2_weight_base(block_conv2_weight_base),
        .block_conv2_index_base(block_conv2_index_base),
        .block_main_mult(block_main_mult),

        .proj_weight_base(proj_weight_base),
        .proj_index_base(proj_index_base),
        .proj_shortcut_mult(proj_shortcut_mult),
        .proj_in_mult(proj_in_mult),

        .block_id_shortcut_mult(block_id_shortcut_mult),
        .block_in_requant_mult(block_in_requant_mult),
        .block_in_requant_en(block_in_requant_en),

        .gap_mult(gap_mult),
        .fc_weight_we(fc_weight_we), .fc_weight_waddr(fc_weight_waddr), .fc_weight_wdata(fc_weight_wdata),
        .fc_index_we(fc_index_we),   .fc_index_waddr(fc_index_waddr),   .fc_index_wdata(fc_index_wdata),
        .fc_bias_we(fc_bias_we),     .fc_bias_waddr(fc_bias_waddr),     .fc_bias_wdata(fc_bias_wdata),

        .logits_out(logits_out),
        .predicted_class(predicted_class),

        .busy(busy), .done(done), .error(error)
    );

    // ------------------------------------------------------------------
    // Testbench memories (staging + references)
    // ------------------------------------------------------------------
    logic [7:0]         w0_mem [0:W0_TOTAL-1];
    logic [2:0]         i0_mem [0:W0_TOTAL-1];
    logic [7:0]         w1_mem [0:W1_TOTAL-1];
    logic [2:0]         i1_mem [0:W1_TOTAL-1];
    logic [7:0]         w2_mem [0:W2_TOTAL-1];
    logic [2:0]         i2_mem [0:W2_TOTAL-1];

    logic signed [31:0] b0_mem [0:B0_TOTAL-1];
    logic signed [31:0] b1_mem [0:B1_TOTAL-1];
    logic signed [31:0] b2_mem [0:B2_TOTAL-1];

    logic [7:0]         image_mem   [0:MAX_IMAGES*IMG_WORDS-1];
    logic [7:0]         ref_stem    [0:MAX_IMAGES*STEM_WORDS-1];
    logic [7:0]         ref_blocks  [0:MAX_IMAGES*BLK_WORDS-1];

    logic [31:0]        stem_mult_mem      [0:15];
    logic [31:0]        conv1_mult_flat    [0:NUM_BLOCKS*64-1];
    logic [31:0]        main_mult_flat     [0:NUM_BLOCKS*64-1];
    logic [31:0]        proj_short_flat    [0:2*64-1];
    logic [31:0]        proj_in_mem        [0:1];
    logic [31:0]        id_short_mem       [0:NUM_BLOCKS-1];
    logic [31:0]        in_req_mult_mem    [0:NUM_BLOCKS-1];
    logic [7:0]         in_req_en_mem      [0:NUM_BLOCKS-1];
    logic [31:0]        gap_mult_mem       [0:0];

    logic [7:0]         fc_w_stage  [0:319];
    logic [3:0]         fc_i_stage  [0:319];
    logic [31:0]        fc_b_stage  [0:9];
    logic [7:0]         ref_gap     [0:MAX_IMAGES*64-1];
    logic [31:0]        ref_logits  [0:MAX_IMAGES*10-1];

    // ------------------------------------------------------------------
    // Run options / bookkeeping
    // ------------------------------------------------------------------
    string  data_dir;
    integer stop_block;
    integer stop_on_fail;
    integer max_cycles;
    integer num_images;
    integer first_image;
    integer cur_image;
    integer image_fail;

    integer cycle_count;
    integer total_fail;
    integer blocks_checked;
    bit     stem_checked;
    string  last_state_name;

    function automatic string fpath(input string name);
        fpath = {data_dir, "/", name};
    endfunction

    function automatic string block_name(input integer b);
        block_name = $sformatf("layer%0d.%0d", (b / 9) + 1, b % 9);
    endfunction

    function automatic integer block_offset(input integer b);
        if (b < 9)       block_offset = b * 16384;
        else if (b < 18) block_offset = 9 * 16384 + (b - 9) * 8192;
        else             block_offset = 9 * 16384 + 9 * 8192 + (b - 18) * 4096;
    endfunction

    function automatic integer block_words(input integer b);
        if (b < 9)       block_words = 16384;
        else if (b < 18) block_words = 8192;
        else             block_words = 4096;
    endfunction

    task automatic check_file(input string filename);
        integer fh;
        begin
            fh = $fopen(filename, "r");
            if (fh == 0)
                $fatal(1, "Cannot open input file: %s (run export_full_system_data.py and check +DATA=)", filename);
            $fclose(fh);
        end
    endtask

    // ------------------------------------------------------------------
    // Watchdog and error monitor
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n)
            cycle_count <= 0;
        else begin
            cycle_count <= cycle_count + 1;
            if (cycle_count > max_cycles)
                $fatal(1, "WATCHDOG: no completion after %0d cycles (DUT state %s, block %0d).",
                       max_cycles, dut.state.name(), dut.block_idx);
        end
    end

    always @(posedge clk) begin
        if (rst_n && (error === 1'b1)) begin
            $display("ERROR: DUT error flag asserted at %0t (state %s, block %0d, eng_error=%b).",
                     $time, dut.state.name(), dut.block_idx, dut.eng_error);
            $fatal(1, "DUT reported an error.");
        end
    end

    // ------------------------------------------------------------------
    // Feature-map comparison against the activation buffer
    // ------------------------------------------------------------------
    task automatic compare_fm(
        input string  what,
        input bit     bank,
        input integer ref_is_stem,
        input integer ref_offset,
        input integer count,
        output integer mismatches
    );
        integer i;
        logic signed [7:0] got;
        logic signed [7:0] exp;
        begin
            mismatches = 0;
            for (i = 0; i < count; i = i + 1) begin
                got = bank ? dut.u_activation_buffer.feature_bank1[i]
                           : dut.u_activation_buffer.feature_bank0[i];
                exp = ref_is_stem ? $signed(ref_stem[cur_image*STEM_WORDS + i])
                                  : $signed(ref_blocks[cur_image*BLK_WORDS + ref_offset + i]);

                if ((^got === 1'bx) || (got !== exp)) begin
                    mismatches = mismatches + 1;
                    if (mismatches <= 10)
                        $display("  MISMATCH %s addr=%0d got=%0d exp=%0d", what, i, got, exp);
                end
            end
        end
    endtask

    task automatic finish_early(input string msg);
        begin
            $display("");
            $display("============================================");
            $display("%s", msg);
            $display("Cycles: %0d   Failures: %0d", cycle_count, total_fail);
            $display("============================================");
            if (total_fail != 0) $fatal(1, "Test finished with failures.");
            $finish;
        end
    endtask

    // Triggered on every state change of the DUT main FSM.
    always @(dut.state) begin : state_monitor
        string  sname;
        integer b;
        integer mm;
        bit     out_bank;

        if (rst_n === 1'b1) begin
            sname = dut.state.name();

            // ---- Stem output: sampled right before the first block-prep pass
            if ((sname == "S_BLOCK_PREP_RD") && (last_state_name == "S_STEM_POST_WR")
                && !stem_checked) begin
                #1;
                compare_fm("stem", 1'b0, 1, 0, STEM_WORDS, mm);
                stem_checked = 1'b1;
                if (mm == 0)
                    $display("[%0t] STEM output PASS (%0d values) cycle=%0d", $time, STEM_WORDS, cycle_count);
                else begin
                    $display("[%0t] STEM output FAIL: %0d mismatches", $time, mm);
                    total_fail = total_fail + 1; image_fail = image_fail + 1;
                    if (stop_on_fail) finish_early("STEM FAILED");
                end
            end

            // ---- Block output: sampled when the block's last residual
            //      write has landed (active_bank toggles one cycle later).
            if (sname == "S_NEXT_BLOCK") begin
                #1;
                b        = dut.block_idx;
                out_bank = ~dut.active_bank;
                blocks_checked = blocks_checked + 1;
                compare_fm($sformatf("block %0d (%s)", b, block_name(b)),
                           out_bank, 0, block_offset(b), block_words(b), mm);
                if (mm == 0)
                    $display("[%0t] BLOCK %2d (%s) PASS (%0d values) cycle=%0d",
                             $time, b, block_name(b), block_words(b), cycle_count);
                else begin
                    $display("[%0t] BLOCK %2d (%s) FAIL: %0d mismatches",
                             $time, b, block_name(b), mm);
                    total_fail = total_fail + 1; image_fail = image_fail + 1;
                    if (stop_on_fail) finish_early($sformatf("BLOCK %0d FAILED", b));
                end

                if (b == stop_block && b != NUM_BLOCKS - 1)
                    finish_early($sformatf("PARTIAL RUN COMPLETE: stopped after block %0d (+STOP_BLOCK)", b));
            end

            last_state_name = sname;
        end
    end

    // ------------------------------------------------------------------
    // Initialisation
    // ------------------------------------------------------------------
    task automatic initialize_signals;
        integer k, c;
        begin
            start = 1'b0;

            img_we = 1'b0; img_waddr = '0; img_wdata = '0;

            for (k = 0; k < 3; k = k + 1) begin
                weight_we[k] = 1'b0; weight_wr_addr[k] = '0; weight_wr_data[k] = '0;
                index_we[k]  = 1'b0; index_wr_addr[k]  = '0; index_wr_data[k]  = '0;
                bias_we[k]   = 1'b0; bias_wr_addr[k]   = '0; bias_wr_data[k]   = '0;
            end

            fc_weight_we = 1'b0; fc_weight_waddr = '0; fc_weight_wdata = '0;
            fc_index_we  = 1'b0; fc_index_waddr  = '0; fc_index_wdata  = '0;
            fc_bias_we   = 1'b0; fc_bias_waddr   = '0; fc_bias_wdata   = '0;

            stem_weight_base = 0;
            stem_index_base  = 0;
            for (k = 0; k < 16; k = k + 1) stem_mult[k] = 0;

            for (k = 0; k < NUM_BLOCKS; k = k + 1) begin
                block_conv1_weight_base[k] = 0;
                block_conv1_index_base[k]  = 0;
                block_conv2_weight_base[k] = 0;
                block_conv2_index_base[k]  = 0;
                block_id_shortcut_mult[k]  = 0;
                block_in_requant_mult[k]   = 32'h80000000;
                block_in_requant_en[k]     = 1'b0;
                for (c = 0; c < 64; c = c + 1) begin
                    block_conv1_mult[k][c] = 0;
                    block_main_mult[k][c]  = 0;
                end
            end

            for (k = 0; k < 2; k = k + 1) begin
                proj_weight_base[k] = 0;
                proj_index_base[k]  = 0;
                proj_in_mult[k]     = 0;
                for (c = 0; c < 64; c = c + 1) proj_shortcut_mult[k][c] = 0;
            end

            gap_mult = 0;

            cycle_count    = 0;
            total_fail     = 0;
            blocks_checked = 0;
            stem_checked   = 1'b0;
            last_state_name = "";
        end
    endtask

    // ------------------------------------------------------------------
    // Load everything from disk into the TB staging memories
    // ------------------------------------------------------------------
    task automatic read_data_files;
        integer k, c;
        begin
            $display("");
            $display("============================================");
            $display("Loading ResNet-56 test data from: %s", data_dir);
            $display("============================================");

            check_file(fpath("input_images.mem"));
            check_file(fpath("stem_outputs.mem"));
            check_file(fpath("block_outputs.mem"));

            check_file(fpath("eng0_weights.mem")); check_file(fpath("eng0_indices.mem")); check_file(fpath("eng0_bias.mem"));
            check_file(fpath("eng1_weights.mem")); check_file(fpath("eng1_indices.mem")); check_file(fpath("eng1_bias.mem"));
            check_file(fpath("eng2_weights.mem")); check_file(fpath("eng2_indices.mem")); check_file(fpath("eng2_bias.mem"));

            check_file(fpath("stem_mult.mem"));
            check_file(fpath("block_conv1_mult.mem"));
            check_file(fpath("block_main_mult.mem"));
            check_file(fpath("block_id_shortcut_mult.mem"));
            check_file(fpath("proj_shortcut_mult.mem"));
            check_file(fpath("proj_in_mult.mem"));
            check_file(fpath("block_in_requant_mult.mem"));
            check_file(fpath("block_in_requant_en.mem"));
            check_file(fpath("gap_mult.mem"));

            check_file(fpath("fc_weights.mem"));
            check_file(fpath("fc_indices.mem"));
            check_file(fpath("fc_bias.mem"));
            check_file(fpath("expected_gap_inputs.mem"));
            check_file(fpath("expected_logits.mem"));

            $readmemh(fpath("input_images.mem"),   image_mem);
            $readmemh(fpath("stem_outputs.mem"),   ref_stem);
            $readmemh(fpath("block_outputs.mem"), ref_blocks);

            $readmemh(fpath("eng0_weights.mem"), w0_mem);
            $readmemh(fpath("eng0_indices.mem"), i0_mem);
            $readmemh(fpath("eng0_bias.mem"),    b0_mem);
            $readmemh(fpath("eng1_weights.mem"), w1_mem);
            $readmemh(fpath("eng1_indices.mem"), i1_mem);
            $readmemh(fpath("eng1_bias.mem"),    b1_mem);
            $readmemh(fpath("eng2_weights.mem"), w2_mem);
            $readmemh(fpath("eng2_indices.mem"), i2_mem);
            $readmemh(fpath("eng2_bias.mem"),    b2_mem);

            $readmemh(fpath("stem_mult.mem"),               stem_mult_mem);
            $readmemh(fpath("block_conv1_mult.mem"),        conv1_mult_flat);
            $readmemh(fpath("block_main_mult.mem"),         main_mult_flat);
            $readmemh(fpath("block_id_shortcut_mult.mem"),  id_short_mem);
            $readmemh(fpath("proj_shortcut_mult.mem"),      proj_short_flat);
            $readmemh(fpath("proj_in_mult.mem"),            proj_in_mem);
            $readmemh(fpath("block_in_requant_mult.mem"),   in_req_mult_mem);
            $readmemh(fpath("block_in_requant_en.mem"),     in_req_en_mem);
            $readmemh(fpath("gap_mult.mem"),                gap_mult_mem);

            $readmemh(fpath("fc_weights.mem"), fc_w_stage);
            $readmemh(fpath("fc_indices.mem"), fc_i_stage);
            $readmemh(fpath("fc_bias.mem"),    fc_b_stage);
            $readmemh(fpath("expected_gap_inputs.mem"), ref_gap);
            $readmemh(fpath("expected_logits.mem"),    ref_logits);

            // ---- X checks (catches short / missing files) ----
            for (k = 0; k < MAX_IMAGES*IMG_WORDS;  k = k + 1) if ($isunknown(image_mem[k]))  $fatal(1, "input_images.mem short at %0d", k);
            for (k = 0; k < MAX_IMAGES*STEM_WORDS; k = k + 1) if ($isunknown(ref_stem[k]))   $fatal(1, "stem_output.mem short at %0d", k);
            for (k = 0; k < MAX_IMAGES*BLK_WORDS;  k = k + 1) if ($isunknown(ref_blocks[k])) $fatal(1, "block_outputs.mem short at %0d", k);
            for (k = 0; k < W0_TOTAL; k = k + 1) if ($isunknown(w0_mem[k]) || $isunknown(i0_mem[k])) $fatal(1, "eng0 weight/index file short at %0d (expected %0d words)", k, W0_TOTAL);
            for (k = 0; k < W1_TOTAL; k = k + 1) if ($isunknown(w1_mem[k]) || $isunknown(i1_mem[k])) $fatal(1, "eng1 weight/index file short at %0d (expected %0d words)", k, W1_TOTAL);
            for (k = 0; k < W2_TOTAL; k = k + 1) if ($isunknown(w2_mem[k]) || $isunknown(i2_mem[k])) $fatal(1, "eng2 weight/index file short at %0d (expected %0d words)", k, W2_TOTAL);
            for (k = 0; k < B0_TOTAL; k = k + 1) if ($isunknown(b0_mem[k])) $fatal(1, "eng0 bias file short at %0d", k);
            for (k = 0; k < B1_TOTAL; k = k + 1) if ($isunknown(b1_mem[k])) $fatal(1, "eng1 bias file short at %0d", k);
            for (k = 0; k < B2_TOTAL; k = k + 1) if ($isunknown(b2_mem[k])) $fatal(1, "eng2 bias file short at %0d", k);

            // ---- Drive the DUT configuration ports ----
            stem_weight_base = 0;
            stem_index_base  = 0;
            for (k = 0; k < 16; k = k + 1) stem_mult[k] = stem_mult_mem[k];

            for (k = 0; k < NUM_BLOCKS; k = k + 1) begin
                block_conv1_weight_base[k] = w1_base(k);
                block_conv1_index_base[k]  = w1_base(k);
                block_conv2_weight_base[k] = w2_base(k);
                block_conv2_index_base[k]  = w2_base(k);

                block_id_shortcut_mult[k]  = id_short_mem[k];
                block_in_requant_mult[k]   = in_req_mult_mem[k];
                block_in_requant_en[k]     = in_req_en_mem[k][0];

                for (c = 0; c < 64; c = c + 1) begin
                    block_conv1_mult[k][c] = conv1_mult_flat[k * 64 + c];
                    block_main_mult[k][c]  = main_mult_flat[k * 64 + c];
                end
            end

            proj_weight_base[0] = PROJ0_BASE;  proj_index_base[0] = PROJ0_BASE;
            proj_weight_base[1] = PROJ1_BASE;  proj_index_base[1] = PROJ1_BASE;
            for (k = 0; k < 2; k = k + 1) begin
                proj_in_mult[k] = proj_in_mem[k];
                for (c = 0; c < 64; c = c + 1)
                    proj_shortcut_mult[k][c] = proj_short_flat[k * 64 + c];
            end

            gap_mult = gap_mult_mem[0];

            $display("Engine0 words: %0d  Engine1 words: %0d  Engine2 words: %0d", W0_TOTAL, W1_TOTAL, W2_TOTAL);
            $display("Shortcut/in-requant: block0 en=%0d mult=%08h | gap_mult=%08h",
                     block_in_requant_en[0], block_in_requant_mult[0], gap_mult);
        end
    endtask

    // ------------------------------------------------------------------
    // Push weights / indices / biases into the three engines
    // (all three engines are loaded in parallel, one word per clock)
    // ------------------------------------------------------------------
    task automatic load_engine_memories;
        integer k;
        integer maxw;
        begin
            $display("Loading engine weights / indices (%0d cycles)...", W1_TOTAL > W0_TOTAL ? W1_TOTAL : W0_TOTAL);

            maxw = (W0_TOTAL > W1_TOTAL) ? W0_TOTAL : W1_TOTAL;

            for (k = 0; k < maxw; k = k + 1) begin
                @(negedge clk);

                weight_we[0] = (k < W0_TOTAL);
                index_we[0]  = (k < W0_TOTAL);
                if (k < W0_TOTAL) begin
                    weight_wr_addr[0] = k; weight_wr_data[0] = w0_mem[k];
                    index_wr_addr[0]  = k; index_wr_data[0]  = i0_mem[k];
                end

                weight_we[1] = (k < W1_TOTAL);
                index_we[1]  = (k < W1_TOTAL);
                if (k < W1_TOTAL) begin
                    weight_wr_addr[1] = k; weight_wr_data[1] = w1_mem[k];
                    index_wr_addr[1]  = k; index_wr_data[1]  = i1_mem[k];
                end

                weight_we[2] = (k < W2_TOTAL);
                index_we[2]  = (k < W2_TOTAL);
                if (k < W2_TOTAL) begin
                    weight_wr_addr[2] = k; weight_wr_data[2] = w2_mem[k];
                    index_wr_addr[2]  = k; index_wr_data[2]  = i2_mem[k];
                end
            end

            @(negedge clk);
            for (k = 0; k < 3; k = k + 1) begin
                weight_we[k] = 1'b0;
                index_we[k]  = 1'b0;
            end

            $display("Loading engine biases...");
            for (k = 0; k < B0_TOTAL; k = k + 1) begin
                @(negedge clk);

                bias_we[0] = 1'b1; bias_wr_addr[0] = k; bias_wr_data[0] = b0_mem[k];

                bias_we[1] = (k < B1_TOTAL);
                if (k < B1_TOTAL) begin bias_wr_addr[1] = k; bias_wr_data[1] = b1_mem[k]; end

                bias_we[2] = (k < B2_TOTAL);
                if (k < B2_TOTAL) begin bias_wr_addr[2] = k; bias_wr_data[2] = b2_mem[k]; end
            end

            @(negedge clk);
            for (k = 0; k < 3; k = k + 1) bias_we[k] = 1'b0;

            $display("Engine memories loaded.");
        end
    endtask

    task automatic load_fc_memories;
        integer k;
        begin
            $display("Loading FC weights / indices / biases...");
            for (k = 0; k < 320; k = k + 1) begin
                @(negedge clk);
                fc_weight_we    = 1'b1; fc_weight_waddr = k; fc_weight_wdata = $signed(fc_w_stage[k]);
                fc_index_we     = 1'b1; fc_index_waddr  = k; fc_index_wdata  = fc_i_stage[k][2:0];
            end
            @(negedge clk);
            fc_weight_we = 1'b0;
            fc_index_we  = 1'b0;

            for (k = 0; k < 10; k = k + 1) begin
                @(negedge clk);
                fc_bias_we = 1'b1; fc_bias_waddr = k; fc_bias_wdata = $signed(fc_b_stage[k]);
            end
            @(negedge clk);
            fc_bias_we = 1'b0;
        end
    endtask

    // Quantised input image -> activation bank 1 (NCHW)
    task automatic load_image(input integer img);
        integer k;
        begin
            $display("Loading input image into activation bank 1...");
            for (k = 0; k < IMG_WORDS; k = k + 1) begin
                @(negedge clk);
                img_we    = 1'b1;
                img_waddr = k;
                img_wdata = $signed(image_mem[img*IMG_WORDS + k]);
            end
            @(negedge clk);
            img_we = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------
    // Final checks: GAP buffer, logits, predicted class
    // ------------------------------------------------------------------
    task automatic check_gap_and_fc;
        integer k;
        integer gap_mm, logit_mm;
        integer best;
        logic signed [31:0] best_val;
        logic signed [31:0] exp_l;
        begin
            gap_mm   = 0;
            logit_mm = 0;

            $display("");
            $display("--------------------------------------------");
            $display("GAP / FC CHECK");
            $display("--------------------------------------------");

            for (k = 0; k < 64; k = k + 1) begin
                if (dut.gap_buf[k] !== $signed(ref_gap[cur_image*64 + k])) begin
                    gap_mm = gap_mm + 1;
                    if (gap_mm <= 10)
                        $display("  GAP MISMATCH ch=%0d got=%0d exp=%0d", k, dut.gap_buf[k], $signed(ref_gap[cur_image*64 + k]));
                end
            end
            $display("GAP buffer mismatches : %0d / 64", gap_mm);

            best     = 0;
            best_val = $signed(ref_logits[cur_image*10]);
            for (k = 0; k < 10; k = k + 1) begin
                exp_l = $signed(ref_logits[cur_image*10 + k]);
                if (exp_l > best_val) begin best_val = exp_l; best = k; end

                if (logits_out[k] !== exp_l) begin
                    logit_mm = logit_mm + 1;
                    $display("  LOGIT MISMATCH class=%0d got=%0d exp=%0d", k, logits_out[k], exp_l);
                end
                else
                    $display("  logit[%0d] = %0d  OK", k, logits_out[k]);
            end
            $display("Logit mismatches      : %0d / 10", logit_mm);

            $display("Predicted class (DUT) : %0d", predicted_class);
            $display("Predicted class (ref) : %0d", best);

            if (predicted_class !== best[3:0]) begin
                logit_mm = logit_mm + 1;
                $display("  PREDICTED CLASS MISMATCH");
            end

            total_fail = total_fail + gap_mm + logit_mm;
            image_fail = image_fail + gap_mm + logit_mm;
        end
    endtask

    // ------------------------------------------------------------------
    // Main sequence
    // ------------------------------------------------------------------
    initial begin : main
        if (!$value$plusargs("DATA=%s", data_dir))           data_dir     = "full_system";
        if (!$value$plusargs("STOP_BLOCK=%d", stop_block))   stop_block   = NUM_BLOCKS - 1;
        if (!$value$plusargs("STOP_ON_FAIL=%d", stop_on_fail)) stop_on_fail = 1;
        if (!$value$plusargs("MAX_CYCLES=%d", max_cycles))   max_cycles   = 1000000000;

        if (!$value$plusargs("NUM_IMAGES=%d", num_images))   num_images   = MAX_IMAGES;
        if (!$value$plusargs("FIRST_IMAGE=%d", first_image)) first_image = 0;
        if (first_image + num_images > MAX_IMAGES)
            $fatal(1, "FIRST_IMAGE + NUM_IMAGES exceeds %0d exported images.", MAX_IMAGES);

        rst_n = 1'b0;
        initialize_signals();

        repeat (10) @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(negedge clk);

        read_data_files();
        load_engine_memories();
        load_fc_memories();
        for (cur_image = first_image; cur_image < first_image + num_images; cur_image = cur_image + 1) begin
            image_fail   = 0;
            stem_checked = 1'b0;
            last_state_name = "";

            $display("");
            $display("============================================");
            $display("IMAGE %0d : starting inference", cur_image);
            $display("  STOP_BLOCK=%0d STOP_ON_FAIL=%0d MAX_CYCLES=%0d", stop_block, stop_on_fail, max_cycles);
            $display("============================================");

            load_image(cur_image);
            cycle_count = 0;

            @(negedge clk);
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;

            while (done !== 1'b1)
                @(posedge clk);
            repeat (5) @(negedge clk);   // let logits_out settle

            $display("IMAGE %0d finished after %0d cycles.", cur_image, cycle_count);

            if (!stem_checked) begin
                $display("WARNING: stem check never executed.");
                total_fail = total_fail + 1; image_fail = image_fail + 1;
            end

            check_gap_and_fc();

            $display("IMAGE %0d : %s", cur_image, (image_fail == 0) ? "PASS" : "FAIL");
        end

        $display("");
        $display("============================================");
        if (total_fail == 0)
            $display("RESNET-56 FULL SYSTEM TEST PASSED (%0d image(s))", num_images);
        else
            $display("RESNET-56 FULL SYSTEM TEST FAILED (%0d failures)", total_fail);
        $display("============================================");

        if (total_fail != 0)
            $fatal(1, "Full-system test failed.");

        $finish;
    end

endmodule
