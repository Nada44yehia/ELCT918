`timescale 1ns/1ps
// Simulation-only DDR word memory for sim_models.sv; not synthesizable.
module ram2ddr_model #(
 parameter integer ADDR_BITS=21, ACK_LAT=6, REL_LAT=3, GAP=4, JITTER=2
)(input wire clk, input wire [26:0] ram_a,
 input wire [15:0] ram_dq_i, output reg [15:0] ram_dq_o=0,
 input wire ram_cen, ram_oen, ram_wen,
 output reg ram_ack=0, output reg calib=0);
 reg [15:0] mem [0:(1<<ADDR_BITS)-1];
 integer n_reads=0, n_writes=0, errors=0;
 integer state=0, timer=0, startup=0;
 reg [26:0] saved_a;
 reg [15:0] saved_data;
 reg saved_wr;
 string filename;
 initial begin
   if ($value$plusargs("DDR_INIT=%s",filename)) $readmemh(filename,mem);
   else $fatal(1,"Missing +DDR_INIT");
 end
 always @(posedge clk) begin
   if (!calib) begin
     startup <= startup+1;
     if (startup==999) calib<=1;
   end else case(state)
     0: if (!ram_cen) begin
       saved_a<=ram_a; saved_data<=ram_dq_i; saved_wr<=!ram_wen;
       if (ram_oen==ram_wen || ram_a[0] || (ram_a>>1)>=(1<<ADDR_BITS)) errors<=errors+1;
       timer<=ACK_LAT+((JITTER>0)?((n_reads+n_writes)%(JITTER+1)):0); state<=1;
     end
     1: if (ram_cen) begin errors<=errors+1; state<=0; end
        else if (timer>0) timer<=timer-1;
        else begin
          if (saved_wr) begin mem[saved_a[ADDR_BITS:1]]<=saved_data; n_writes<=n_writes+1; end
          else begin ram_dq_o<=mem[saved_a[ADDR_BITS:1]]; n_reads<=n_reads+1; end
          ram_ack<=1; state<=2;
        end
     2: if (ram_cen) begin timer<=REL_LAT; state<=3; end
     3: if (timer>0) timer<=timer-1;
        else begin ram_ack<=0; timer<=GAP; state<=4; end
     4: if (timer>0) timer<=timer-1; else state<=0;
     default: state<=0;
   endcase
 end
endmodule
