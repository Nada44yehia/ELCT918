`timescale 1ns/1ps
module tb_ddr_bram_loader;
 reg clk=0,ui_clk=0,rst=1,stall=0;always #10 clk=~clk;always #6.25 ui_clk=~ui_clk;
 reg host_valid=0,host_write=1,start=0;reg [25:0] host_addr=0,base_word=0;reg [15:0] host_data=0;
 reg [26:0] word_count=0;wire busy,done,error;wire [26:0] transferred;
 wire lv,ready,rv,fault,we;wire [25:0] la;wire [15:0] rd,bd,dqi,dqo;wire [26:0] a;wire cen,wen,oen,ub,lb,cal,ack;
 wire [11:0] ba;reg [11:0] check_addr=0;wire [15:0] check_data;
 ddr_word_master #(.TIMEOUT(256)) m(.clk(clk),.rst(rst),.calib_i(cal),.ram_ack_i(ack),.ram_dq_o(dqo),.req_valid(busy?lv:host_valid),.req_write(busy?1'b0:host_write),.req_addr(busy?la:host_addr),.req_data(host_data),.req_ready(ready),.rsp_valid(rv),.rsp_data(rd),.fault(fault),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb));
 ddr_bram_loader #(.DEPTH(4096)) l(.clk(clk),.rst(rst),.start(start),.base_word(base_word),.word_count(word_count),.busy(busy),.done(done),.error(error),.transferred(transferred),.req_valid(lv),.req_addr(la),.req_ready(ready),.rsp_valid(rv),.rsp_data(rd),.master_fault(fault),.bram_we(we),.bram_addr(ba),.bram_data(bd));
 ram2ddr_model d(.ui_clk(ui_clk),.rst(rst),.stall(stall),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb),.calib_o(cal),.ram_ack_o(ack),.ram_dq_o(dqo));
 BRAM_top #(.DATA_W(16),.DEPTH(4096)) b(.clk(clk),.en(1'b1),.w_en(we),.addr(busy?ba:check_addr),.data_in(bd),.data_out(check_data));
 function automatic [15:0] pattern(input integer i);pattern=(i*73)^16'hA5A5;endfunction
 integer i;time t0;
 task automatic load(input [25:0] base,input [26:0] count);begin
 @(negedge clk);base_word=base;word_count=count;start=1;@(negedge clk);start=0;wait(done);@(negedge clk);end endtask
 initial begin
 repeat(5)@(negedge clk);rst=0;wait(ready);
 for(i=0;i<4096;i=i+1)begin
 @(negedge clk);host_addr=123+i;host_data=pattern(i);host_valid=1;
 @(posedge clk);while(!ready)@(posedge clk);@(negedge clk);host_valid=0;wait(rv);@(negedge clk);
 end
 $display("PASS: 4096 DDR writes");t0=$time;load(123,4096);
 if(error||transferred!=4096)$fatal(1,"Loader failed");
 $display("Transfer cycles: %0d",($time-t0)/20);
 for(i=0;i<4096;i=i+1)begin @(negedge clk);check_addr=i;@(negedge clk);if(check_data!==pattern(i))$fatal(1,"BRAM mismatch at %0d",i);end
 $display("PASS: 4096 DDR-to-BRAM words, zero mismatches");
 load(0,0);if(error||transferred!=0)$fatal(1,"Zero count failed");
 load(0,4097);if(!error)$fatal(1,"Bounds check failed");
 load(26'h3ffffff,2);if(!error)$fatal(1,"Address overflow check failed");
 $display("PASS: zero count and bounds checks");
 stall=1;load(123,1);if(!error||!fault)$fatal(1,"Timeout check failed");
 $display("PASS: timeout detection");$display("ALL DDR BRAM TESTS PASSED");$finish;
 end
 initial begin #20000000;$fatal(1,"Watchdog");end
endmodule
