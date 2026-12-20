`timescale 1ns/1ps
// =============================================================================
// sim_models.sv  --  SIMULATION-ONLY models for nexys4_ddr_fss_top.
//   DO NOT add this file to the Vivado project: the real clk_wiz_0, ram2ddr
//   (+ MIG), UART_RX/UART_TX, RMII, udp_rx and debug_7seg IP/sources replace it.
//   Needs ram2ddr_model.sv (behavioural DDR with the real ack handshake).
// =============================================================================

// ---- clocking wizard: 200 / 100 / 50 MHz from the 100 MHz board clock -------
module clk_wiz_0(input clk_in1, input reset, output clk_out1, output clk_out2,
                 output clk_out3, output reg locked);
    reg c200 = 1'b0, c50 = 1'b0;
    always #2.5 c200 = ~c200;
    always @(posedge clk_in1) c50 <= ~c50;
    assign clk_out1 = c200;
    assign clk_out2 = clk_in1;
    assign clk_out3 = c50;
    initial begin locked = 1'b0; #2000 locked = 1'b1; end
endmodule

// ---- ram2ddr: user side = behavioural model, DDR2 pins tied off --------------
module ram2ddr(
    input  wire        clk_200MHz_i, rst_i,
    input  wire [11:0] device_temp_i,
    input  wire [26:0] ram_a,
    input  wire [15:0] ram_dq_i,
    output wire [15:0] ram_dq_o,
    input  wire        ram_cen, ram_oen, ram_wen, ram_ub, ram_lb,
    output wire        calib_o, ram_ack_o,
    output wire [12:0] ddr2_addr, output wire [2:0] ddr2_ba,
    output wire ddr2_ras_n, ddr2_cas_n, ddr2_we_n,
    output wire [0:0] ddr2_ck_p, ddr2_ck_n, ddr2_cke, ddr2_cs_n,
    output wire [1:0] ddr2_dm, output wire [0:0] ddr2_odt,
    inout  wire [15:0] ddr2_dq, inout wire [1:0] ddr2_dqs_p, ddr2_dqs_n);
    assign {ddr2_addr, ddr2_ba, ddr2_ras_n, ddr2_cas_n, ddr2_we_n} = '0;
    assign {ddr2_ck_p, ddr2_ck_n, ddr2_cke, ddr2_cs_n, ddr2_dm, ddr2_odt} = '0;
    ram2ddr_model #(.ADDR_BITS(21), .ACK_LAT(6), .REL_LAT(3), .GAP(4), .JITTER(2)) model (
        .clk(clk_200MHz_i), .ram_a(ram_a), .ram_dq_i(ram_dq_i), .ram_dq_o(ram_dq_o),
        .ram_cen(ram_cen), .ram_oen(ram_oen), .ram_wen(ram_wen),
        .ram_ack(ram_ack_o), .calib(calib_o));
endmodule

// ---- UART receiver: 8N1, LSB first, byte_done = 1-cycle pulse ----------------
module UART_RX #(parameter CLK_FREQ=100_000_000, BAUD=115200, OS=16)(
    input clk, reset, data_in, output reg [7:0] data_out, output reg byte_done,
    output parity_error, framing_error);
    localparam integer BIT = CLK_FREQ / BAUD;
    assign parity_error = 1'b0; assign framing_error = 1'b0;
    integer cnt, nbit; reg busy; reg [7:0] sh;
    always @(posedge clk) begin
        byte_done <= 1'b0;
        if (reset) begin busy <= 0; cnt <= 0; nbit <= 0; end
        else if (!busy) begin
            if (!data_in) begin busy <= 1; cnt <= BIT + BIT/2; nbit <= 0; end   // sample mid data bit 0
        end else if (cnt != 0) cnt <= cnt - 1;
        else if (nbit < 8) begin sh <= {data_in, sh[7:1]}; nbit <= nbit + 1; cnt <= BIT - 1; end
        else begin data_out <= sh; byte_done <= 1'b1; busy <= 0; end             // stop bit time
    end
endmodule

// ---- UART transmitter: tx_start pulse, tx_busy while sending, tx_done pulse -----
module UART_TX #(parameter CLK_FREQ=100_000_000, BAUD=115200)(
    input clk, reset, input [7:0] data_in, input tx_start,
    output reg tx_out, output reg tx_busy, output reg tx_done);
    localparam integer BIT = CLK_FREQ / BAUD;
    integer cnt, nbit; reg [9:0] sh;
    always @(posedge clk) begin
        tx_done <= 1'b0;
        if (reset) begin tx_out <= 1; tx_busy <= 0; cnt <= 0; nbit <= 0; end
        else if (!tx_busy) begin
            if (tx_start) begin sh <= {1'b1, data_in, 1'b0}; tx_busy <= 1; nbit <= 0; cnt <= BIT - 1; tx_out <= 1'b0; end
        end else if (cnt != 0) cnt <= cnt - 1;
        else if (nbit < 9) begin nbit <= nbit + 1; tx_out <= sh[nbit+1]; cnt <= BIT - 1; end
        else begin tx_busy <= 0; tx_done <= 1; tx_out <= 1; end
    end
endmodule

// ---- Ethernet is not exercised (DDR is back-door preloaded): tied-off stubs ----
module RMII(input clk50, rst, input [1:0] data_in, input ready,
            output [7:0] data_out, output valid, success, error);
    assign data_out = 8'd0; assign valid = 1'b0; assign success = 1'b0; assign error = 1'b0;
endmodule
module udp_rx #(parameter [47:0] MY_MAC=0, parameter [15:0] UDP_PORT=0)(
    input clk, rst, input [7:0] rx_data, input rx_valid, rx_sof, rx_eof, rx_err,
    output [7:0] pl_data, output pl_valid, output [10:0] pl_addr,
    output pkt_good, pkt_bad, pkt_other, output [10:0] pkt_len);
    assign pl_data = 0; assign pl_valid = 0; assign pl_addr = 0;
    assign pkt_good = 0; assign pkt_bad = 0; assign pkt_other = 0; assign pkt_len = 0;
endmodule
module debug_7seg #(parameter CLK_FREQ=0, REFRESH_HZ=0)(
    input clk, reset, input [3:0] current_state,
    output [6:0] seg, output dp, output [3:0] an);
    assign seg = 7'h7F; assign dp = 1'b1; assign an = 4'hF;
endmodule
