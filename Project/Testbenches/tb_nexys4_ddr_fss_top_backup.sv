`timescale 1ns/1ps
// =============================================================================
// tb_nexys4_ddr_fss_top -- self-checking testbench for the board top level.
//
// Drives the real UART command protocol of nexys4_ddr_fss_top against a
// behavioural DDR2 (preloaded back-door, so Ethernet is not exercised).
//
//   +DDR_INIT=<ddr_init.hex>   DDR image (pack_ddr_image.py)         [required]
//   +IMGS=<images_hwc.mem>     images, HWC bytes (SET_IMG check)
//   +EXPECT=<expected_logits.mem>  10 x 32-bit hex per image (RESULT check)
//   +NIMG=<n>                  number of images to test (default 1)
//   +RUN                       also run the network (full inference: long)
//   +TIMEOUT_MS=<ms>           RUN timeout in simulated ms (default 400)
//   +VERBOSE                   print layer progress during RUN
// =============================================================================
module tb_nexys4_ddr_fss_top;
    localparam real BIT_NS = 1.0e9 / 115200.0;

    reg CLK100MHZ = 0, CPU_RESETN = 0, uart_rxd = 1;
    wire uart_txd, eth_rstn, eth_refclk, dp;
    wire [15:0] LED; wire [7:0] an; wire [6:0] seg;
    wire [12:0] ddr2_addr; wire [2:0] ddr2_ba; wire ddr2_ras_n, ddr2_cas_n, ddr2_we_n;
    wire [0:0] ddr2_ck_p, ddr2_ck_n, ddr2_cke, ddr2_cs_n, ddr2_odt; wire [1:0] ddr2_dm;
    wire [15:0] ddr2_dq; wire [1:0] ddr2_dqs_p, ddr2_dqs_n;

    always #5 CLK100MHZ = ~CLK100MHZ;

    nexys4_ddr_fss_top #(.PHY_RST_CYCLES(100)) dut (
        .CLK100MHZ(CLK100MHZ), .CPU_RESETN(CPU_RESETN), .uart_rxd(uart_rxd), .uart_txd(uart_txd),
        .eth_rstn(eth_rstn), .eth_refclk(eth_refclk), .eth_crsdv(1'b0), .eth_rxd(2'b00), .eth_rxerr(1'b0),
        .LED(LED), .an(an), .seg(seg), .dp(dp),
        .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba), .ddr2_ras_n(ddr2_ras_n), .ddr2_cas_n(ddr2_cas_n),
        .ddr2_we_n(ddr2_we_n), .ddr2_ck_p(ddr2_ck_p), .ddr2_ck_n(ddr2_ck_n), .ddr2_cke(ddr2_cke),
        .ddr2_cs_n(ddr2_cs_n), .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
        .ddr2_dq(ddr2_dq), .ddr2_dqs_p(ddr2_dqs_p), .ddr2_dqs_n(ddr2_dqs_n));

    // ---------------- bookkeeping ----------------
    integer errors = 0, checks = 0;
    task automatic check(input bit ok, input string msg);
        checks++;
        if (!ok) begin errors++; $display("[%0t] FAIL: %s", $time, msg); end
        else $display("[%0t] ok  : %s", $time, msg);
    endtask

    // ---------------- UART host side ----------------
    task automatic uart_send(input [7:0] b);
        integer i;
        begin
            uart_rxd = 0; #(BIT_NS);
            for (i = 0; i < 8; i++) begin uart_rxd = b[i]; #(BIT_NS); end
            uart_rxd = 1; #(BIT_NS * 1.5);
        end
    endtask

    // Background receiver: every byte the DUT sends is pushed into a queue, so a
    // reply is never missed even if it starts before uart_send() has returned.
    reg [7:0] rxq [$];
    initial begin : mon
        reg [7:0] d; integer i;
        forever begin
            @(negedge uart_txd);
            #(BIT_NS * 1.5);
            for (i = 0; i < 8; i++) begin d[i] = uart_txd; #(BIT_NS); end
            rxq.push_back(d);
        end
    end

    // returns got=0 on timeout
    task automatic uart_recv(output [7:0] b, output bit got, input real timeout_ns);
        real t0;
        begin
            got = 0; b = 8'h00; t0 = $realtime;
            while (rxq.size() == 0 && ($realtime - t0) < timeout_ns) #(BIT_NS / 4.0);
            if (rxq.size() != 0) begin b = rxq.pop_front(); got = 1; end
        end
    endtask

    // one-byte command with a one-byte reply
    task automatic cmd1(input [7:0] op, output [7:0] reply, output bit got);
        begin uart_send(op); uart_recv(reply, got, 5.0e6); end
    endtask

    // ---------------- reference data ----------------
    reg [7:0]  imgs [0:5*3072-1];
    reg [31:0] expl [0:5*10-1];
    bit have_imgs = 0, have_exp = 0;
    integer nimg = 1;
    bit do_run = 0, verbose = 0;
    integer timeout_ms = 400;
    string  fn;

    // ---------------- main sequence ----------------
    reg [7:0] r; bit got; integer k, n, mism;
    reg [7:0] rb [0:48];
    reg signed [31:0] lg [0:9];
    reg [63:0] cyc; integer best; bit okc;

    initial begin
        if (!$value$plusargs("DDR_INIT=%s", fn)) $fatal(1, "need +DDR_INIT=<ddr_init.hex>");
        if ($value$plusargs("IMGS=%s", fn))   begin $readmemh(fn, imgs); have_imgs = 1; end
        if ($value$plusargs("EXPECT=%s", fn)) begin $readmemh(fn, expl); have_exp  = 1; end
        void'($value$plusargs("NIMG=%d", nimg));
        void'($value$plusargs("TIMEOUT_MS=%d", timeout_ms));
        do_run  = $test$plusargs("RUN");
        verbose = $test$plusargs("VERBOSE");

        // reset, wait for lock and DDR calibration
        #200 CPU_RESETN = 1;
        wait (dut.locked === 1'b1);
        wait (dut.calib_raw === 1'b1);
        repeat (50) @(posedge dut.clk100);
        check(!dut.rst100, "reset released after clock lock");

        // ---- 1. basic commands ----
        cmd1(8'h01, r, got); check(got && r == 8'hAA, $sformatf("PING -> 0xAA (got %02h)", r));
        cmd1(8'h00, r, got); check(got && r == 8'h06, $sformatf("NOP -> ACK (got %02h)", r));
        cmd1(8'h03, r, got); check(got && r[5:3] == 3'b000 && r[2] == 1'b1 && r[1:0] == 2'b00,
                                   $sformatf("STATUS idle, calibrated, no errors (got %02h)", r));
        cmd1(8'h7F, r, got); check(got && r == 8'h15, $sformatf("unknown opcode -> ERR (got %02h)", r));
        cmd1(8'h03, r, got); check(got && r[4] == 1'b1, $sformatf("STATUS shows sticky error (got %02h)", r));
        cmd1(8'h02, r, got); check(got && r == 8'h06, "RESET -> ACK");
        cmd1(8'h03, r, got); check(got && r[5:3] == 3'b000, $sformatf("STATUS error cleared (got %02h)", r));

        // ---- 2. per image: SET_IMG [, RUN, RESULT] ----
        for (n = 0; n < nimg; n++) begin
            uart_send(8'h14); uart_send(n[7:0]); uart_recv(r, got, 400.0e6);
            check(got && r == 8'h06, $sformatf("SET_IMG %0d -> ACK (got %02h)", n, r));
            if (have_imgs) begin
                mism = 0;
                for (k = 0; k < 3072; k++) if (dut.u_net.fm0[k] !== imgs[n*3072 + k]) begin
                    if (mism < 5) $display("   fm0[%0d]=%02h expected %02h", k, dut.u_net.fm0[k], imgs[n*3072 + k]);
                    mism++;
                end
                check(mism == 0, $sformatf("image %0d: fm0 matches the DDR image (%0d mismatches)", n, mism));
            end

            if (do_run) begin
                uart_send(8'h20);
                fork : run_wait
                    begin
                        uart_recv(r, got, timeout_ms * 1.0e6);
                        disable prog;
                    end
                    begin : prog
                        forever begin
                            #(1.0e6);
                            if (verbose) $display("[%0t] run: mode=%0d block=%0d state=%0d cycles=%0d fault=%b",
                                $time, dut.u_net.mode, dut.u_net.block_idx, dut.u_net.state, dut.net_cycles, dut.mst_fault);
                        end
                    end
                join
                check(got && r == 8'h06, $sformatf("RUN image %0d -> ACK, no network error (got %02h, got=%0d)", n, r, got));
                if (got) begin
                    uart_send(8'h21);
                    for (k = 0; k < 49; k++) begin uart_recv(rb[k], got, 20.0e6); if (!got) k = 100; end
                    if (k > 49) check(0, "RESULT: timeout while reading the 49 bytes");
                    else begin
                        for (k = 0; k < 10; k++) lg[k] = {rb[4*k], rb[4*k+1], rb[4*k+2], rb[4*k+3]};
                        cyc = {rb[40], rb[41], rb[42], rb[43], rb[44], rb[45], rb[46], rb[47]};
                        best = 0; for (k = 1; k < 10; k++) if (lg[k] > lg[best]) best = k;
                        $display("   logits: %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d  class=%0d  cycles=%0d (%0.2f ms @100 MHz)",
                            lg[0], lg[1], lg[2], lg[3], lg[4], lg[5], lg[6], lg[7], lg[8], lg[9], rb[48], cyc, cyc * 1.0e-5);
                        check(rb[48][3:0] == best[3:0], $sformatf("class byte (%0d) = argmax of logits (%0d)", rb[48], best));
                        check(cyc != 0, "cycle counter is non-zero");
                        if (have_exp) begin
                            mism = 0;
                            for (k = 0; k < 10; k++) if (lg[k] !== $signed(expl[n*10 + k])) begin
                                $display("   logit[%0d] = %0d, expected %0d", k, lg[k], $signed(expl[n*10 + k])); mism++;
                            end
                            check(mism == 0, $sformatf("image %0d: all 10 logits match the Python reference", n));
                        end
                    end
                end
                cmd1(8'h03, r, got); check(got && r[5:3] == 3'b000, $sformatf("STATUS after run: no fault/error (got %02h)", r));
            end
        end

        $display("--------------------------------------------------");
        if (errors == 0) $display("TB PASS: %0d checks", checks);
        else             $display("TB FAIL: %0d of %0d checks failed", errors, checks);
        $display("DDR model: %0d reads, %0d writes, %0d protocol errors",
                 dut.u_ram.model.n_reads, dut.u_ram.model.n_writes, dut.u_ram.model.errors);
        if (dut.u_ram.model.errors != 0) $fatal(1, "DDR model protocol errors");
        if (errors != 0) $fatal(1, "testbench failed");
        $finish;
    end

    initial begin #(64'd20_000_000_000); $fatal(1, "global watchdog (20 s simulated)"); end
endmodule
