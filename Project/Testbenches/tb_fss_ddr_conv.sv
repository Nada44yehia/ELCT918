`timescale 1ns/1ps
module tb_fss_ddr_conv;
 reg clk=0,ui_clk=0,rst=1,start=0,act_we=0;always #10 clk=~clk;always #6.25 ui_clk=~ui_clk;
 reg [31:0] act_addr=0;reg [7:0] act_data=0;
 wire busy,done,error,valid,ready,rv,fault,cal,ack,cen,wen,oen,ub,lb,ov;wire [25:0] req_addr;wire [26:0] a;wire [15:0] rd,dqi,dqo;wire [31:0] oa,od;wire [63:0] cycles;
 fss_ddr_conv #(.NUM_PE(16)) dut(.clk(clk),.rst(rst),.start(start),.record_id(6'd2),.cfg_iw(6'd32),.cfg_ow(6'd32),.cfg_ic(7'd16),.cfg_oc(7'd16),.cfg_kernel1(1'b0),.cfg_stride2(1'b0),.act_we(act_we),.act_addr(act_addr),.act_data(act_data),.busy(busy),.done(done),.error(error),.req_valid(valid),.req_addr(req_addr),.req_ready(ready),.rsp_valid(rv),.rsp_data(rd),.master_fault(fault),.out_valid(ov),.out_addr(oa),.out_data(od),.cycles(cycles));
 ddr_word_master m(.clk(clk),.rst(rst),.calib_i(cal),.ram_ack_i(ack),.ram_dq_o(dqo),.req_valid(valid),.req_write(1'b0),.req_addr(req_addr),.req_data(16'd0),.req_ready(ready),.rsp_valid(rv),.rsp_data(rd),.fault(fault),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb));
 ram2ddr_model #(.DEPTH(437308)) d(.ui_clk(ui_clk),.rst(rst),.stall(1'b0),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb),.calib_o(cal),.ram_ack_o(ack),.ram_dq_o(dqo));
 reg [7:0] acts[0:16383];reg [31:0] expected[0:16383];integer i,count=0;
 always @(negedge clk)if(!rst&&ov)begin if(count>=16384||oa!==count||od!==expected[count])$fatal(1,"Mismatch %0d got %h expected %h",count,od,expected[count]);count=count+1;end
 initial begin
 $readmemh("C:/Users/samas/Downloads/ResNet56_Project/FullSystem/memory/ddr_packed/ddr_image.mem",d.mem);
 $readmemh("C:/Users/samas/Downloads/ResNet56_Project/FullSystem/compute_data/rt_real_a.mem",acts);
 $readmemh("C:/Users/samas/Downloads/ResNet56_Project/FullSystem/compute_data/rt_real_e.mem",expected);
 for(i=0;i<16384;i=i+1)if($isunknown(acts[i])||$isunknown(expected[i]))$fatal(1,"Missing reference");
 repeat(5)@(negedge clk);rst=0;wait(ready);@(negedge clk);
 for(i=0;i<16384;i=i+1)begin act_we=1;act_addr=i;act_data=acts[i];@(negedge clk);end
 act_we=0;start=1;@(negedge clk);start=0;wait(done);@(negedge clk);#1;
 if(error||count!=16384)$fatal(1,"Failed count=%0d",count);
 $display("PASS: DDR-loaded layer1.0.conv2; %0d INT32 outputs; zero mismatches; compute cycles=%0d",count,cycles);$finish;
 end
 initial begin #1000000000;$fatal(1,"Watchdog");end
endmodule
