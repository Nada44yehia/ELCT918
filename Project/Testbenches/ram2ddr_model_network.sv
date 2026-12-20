`timescale 1ns/1ps
// Protocol model only; not a MIG/DDR2 timing model. Independent 80 MHz clock.
module ram2ddr_model #(parameter DEPTH=65536)(input wire ui_clk,rst,stall,
 input wire [26:0] ram_a,input wire [15:0] ram_dq_i,input wire ram_cen,ram_wen,ram_oen,ram_ub,ram_lb,
 output reg calib_o,ram_ack_o,output reg [15:0] ram_dq_o);
 reg [15:0] mem[0:DEPTH-1];reg [26:0] addr;reg [15:0] data;reg wr;
 integer state,delay_count,cal_count;reg [47:0] sync1,sync2;
 always @(posedge ui_clk) begin
 if(rst) begin sync1<={43'd0,5'b11100};sync2<={43'd0,5'b11100};calib_o<=0;ram_ack_o<=0;ram_dq_o<=0;state<=0;delay_count<=0;cal_count<=0;addr<=0;data<=0;wr<=0;end
 else begin
 sync1<={ram_a,ram_dq_i,ram_cen,ram_oen,ram_wen,ram_ub,ram_lb};sync2<=sync1;
 if(!calib_o) begin cal_count<=cal_count+1;if(cal_count==20)calib_o<=1;end
 case(state)
 0: if(calib_o&&!sync2[4]) begin
  if(sync2[2]==sync2[3]||sync2[0]||sync2[1]||sync2[21]||sync2[47:22]>=DEPTH) $fatal(1,"Invalid DDR request");
  addr<=sync2[47:21];data<=sync2[20:5];wr<=!sync2[2];delay_count<=$urandom_range(2,12);state<=1;end
 1: if(!stall) begin if(delay_count==0) begin
  if(wr)mem[addr[26:1]]<=data;else ram_dq_o<=mem[addr[26:1]];
  state<=2;end else delay_count<=delay_count-1;end
 2: begin ram_ack_o<=1;state<=3;end
 3: if(sync2[4]) begin ram_ack_o<=0;state<=0;end
 endcase
 end end
endmodule
