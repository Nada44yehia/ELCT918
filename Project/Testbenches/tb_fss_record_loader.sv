`timescale 1ns/1ps
module tb_fss_record_loader;
 reg clk=0,ui_clk=0,rst=1,start=0;always #10 clk=~clk;always #6.25 ui_clk=~ui_clk;
 reg [5:0] id=0;reg [14:0] ra=0;wire [15:0] q,rd,dqi,dqo;wire [25:0] req_addr;wire [26:0] a;wire valid,ready,rv,fault,cal,ack,cen,wen,oen,ub,lb,busy,done,error,pv;wire [1:0] pk;wire [14:0] pa;wire [31:0] pd;
 fss_record_loader dut(clk,rst,start,id,busy,done,error,valid,req_addr,ready,rv,rd,fault,ra,q,pv,pk,pa,pd);
 ddr_word_master m(.clk(clk),.rst(rst),.calib_i(cal),.ram_ack_i(ack),.ram_dq_o(dqo),.req_valid(valid),.req_write(1'b0),.req_addr(req_addr),.req_data(16'd0),.req_ready(ready),.rsp_valid(rv),.rsp_data(rd),.fault(fault),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb));
 ram2ddr_model #(.DEPTH(437308)) d(.ui_clk(ui_clk),.rst(rst),.stall(1'b0),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb),.calib_o(cal),.ram_ack_o(ack),.ram_dq_o(dqo));
 reg [15:0] golden[0:437307];integer base[0:57],n[0:57],nw[0:57],nb[0:57],nm[0:57],ne[0:57];integer r,i,seen=0,total=0,decoded=0,idx,k,offset;reg [31:0] exp;
 always @(negedge clk) if(pv) begin
 if(seen<nw[r])begin k=0;idx=seen;offset=base[r]+idx;exp={21'd0,golden[offset][10:0]};end
 else if(seen<nw[r]+nb[r])begin k=1;idx=seen-nw[r];offset=base[r]+nw[r]+2*idx;exp={golden[offset+1],golden[offset]};end
 else if(seen<nw[r]+nb[r]+nm[r])begin k=2;idx=seen-nw[r]-nb[r];offset=base[r]+nw[r]+2*nb[r]+2*idx;exp={golden[offset+1],golden[offset]};end
 else begin k=3;idx=seen-nw[r]-nb[r]-nm[r];offset=base[r]+nw[r]+2*nb[r]+2*nm[r]+2*idx;exp={golden[offset+1],golden[offset]};end
 if(pk!==k[1:0]||pa!==idx[14:0]||pd!==exp)$fatal(1,"Decode mismatch record %0d item %0d",r,seen);seen=seen+1;decoded=decoded+1;
 end
 initial begin
 $readmemh("C:/Users/samas/Downloads/ResNet56_Project/FullSystem/memory/ddr_packed/ddr_image.mem",d.mem);
 $readmemh("C:/Users/samas/Downloads/ResNet56_Project/FullSystem/simulation/ddr_golden.mem",golden);
 base[0]=0;n[0]=320;nw[0]=256;nb[0]=16;nm[0]=16;ne[0]=0;
 base[1]=320;n[1]=1348;nw[1]=1280;nb[1]=16;nm[1]=16;ne[1]=2;
 base[2]=1668;n[2]=1346;nw[2]=1280;nb[2]=16;nm[2]=16;ne[2]=1;
 base[3]=3014;n[3]=1348;nw[3]=1280;nb[3]=16;nm[3]=16;ne[3]=2;
 base[4]=4362;n[4]=1346;nw[4]=1280;nb[4]=16;nm[4]=16;ne[4]=1;
 base[5]=5708;n[5]=1348;nw[5]=1280;nb[5]=16;nm[5]=16;ne[5]=2;
 base[6]=7056;n[6]=1346;nw[6]=1280;nb[6]=16;nm[6]=16;ne[6]=1;
 base[7]=8402;n[7]=1348;nw[7]=1280;nb[7]=16;nm[7]=16;ne[7]=2;
 base[8]=9750;n[8]=1346;nw[8]=1280;nb[8]=16;nm[8]=16;ne[8]=1;
 base[9]=11096;n[9]=1348;nw[9]=1280;nb[9]=16;nm[9]=16;ne[9]=2;
 base[10]=12444;n[10]=1346;nw[10]=1280;nb[10]=16;nm[10]=16;ne[10]=1;
 base[11]=13790;n[11]=1348;nw[11]=1280;nb[11]=16;nm[11]=16;ne[11]=2;
 base[12]=15138;n[12]=1346;nw[12]=1280;nb[12]=16;nm[12]=16;ne[12]=1;
 base[13]=16484;n[13]=1348;nw[13]=1280;nb[13]=16;nm[13]=16;ne[13]=2;
 base[14]=17832;n[14]=1346;nw[14]=1280;nb[14]=16;nm[14]=16;ne[14]=1;
 base[15]=19178;n[15]=1348;nw[15]=1280;nb[15]=16;nm[15]=16;ne[15]=2;
 base[16]=20526;n[16]=1346;nw[16]=1280;nb[16]=16;nm[16]=16;ne[16]=1;
 base[17]=21872;n[17]=1348;nw[17]=1280;nb[17]=16;nm[17]=16;ne[17]=2;
 base[18]=23220;n[18]=1346;nw[18]=1280;nb[18]=16;nm[18]=16;ne[18]=1;
 base[19]=24566;n[19]=2692;nw[19]=2560;nb[19]=32;nm[19]=32;ne[19]=2;
 base[20]=27258;n[20]=4738;nw[20]=4608;nb[20]=32;nm[20]=32;ne[20]=1;
 base[21]=31996;n[21]=642;nw[21]=512;nb[21]=32;nm[21]=32;ne[21]=1;
 base[22]=32638;n[22]=4740;nw[22]=4608;nb[22]=32;nm[22]=32;ne[22]=2;
 base[23]=37378;n[23]=4738;nw[23]=4608;nb[23]=32;nm[23]=32;ne[23]=1;
 base[24]=42116;n[24]=4740;nw[24]=4608;nb[24]=32;nm[24]=32;ne[24]=2;
 base[25]=46856;n[25]=4738;nw[25]=4608;nb[25]=32;nm[25]=32;ne[25]=1;
 base[26]=51594;n[26]=4740;nw[26]=4608;nb[26]=32;nm[26]=32;ne[26]=2;
 base[27]=56334;n[27]=4738;nw[27]=4608;nb[27]=32;nm[27]=32;ne[27]=1;
 base[28]=61072;n[28]=4740;nw[28]=4608;nb[28]=32;nm[28]=32;ne[28]=2;
 base[29]=65812;n[29]=4738;nw[29]=4608;nb[29]=32;nm[29]=32;ne[29]=1;
 base[30]=70550;n[30]=4740;nw[30]=4608;nb[30]=32;nm[30]=32;ne[30]=2;
 base[31]=75290;n[31]=4738;nw[31]=4608;nb[31]=32;nm[31]=32;ne[31]=1;
 base[32]=80028;n[32]=4740;nw[32]=4608;nb[32]=32;nm[32]=32;ne[32]=2;
 base[33]=84768;n[33]=4738;nw[33]=4608;nb[33]=32;nm[33]=32;ne[33]=1;
 base[34]=89506;n[34]=4740;nw[34]=4608;nb[34]=32;nm[34]=32;ne[34]=2;
 base[35]=94246;n[35]=4738;nw[35]=4608;nb[35]=32;nm[35]=32;ne[35]=1;
 base[36]=98984;n[36]=4740;nw[36]=4608;nb[36]=32;nm[36]=32;ne[36]=2;
 base[37]=103724;n[37]=4738;nw[37]=4608;nb[37]=32;nm[37]=32;ne[37]=1;
 base[38]=108462;n[38]=9476;nw[38]=9216;nb[38]=64;nm[38]=64;ne[38]=2;
 base[39]=117938;n[39]=18690;nw[39]=18432;nb[39]=64;nm[39]=64;ne[39]=1;
 base[40]=136628;n[40]=1282;nw[40]=1024;nb[40]=64;nm[40]=64;ne[40]=1;
 base[41]=137910;n[41]=18692;nw[41]=18432;nb[41]=64;nm[41]=64;ne[41]=2;
 base[42]=156602;n[42]=18690;nw[42]=18432;nb[42]=64;nm[42]=64;ne[42]=1;
 base[43]=175292;n[43]=18692;nw[43]=18432;nb[43]=64;nm[43]=64;ne[43]=2;
 base[44]=193984;n[44]=18690;nw[44]=18432;nb[44]=64;nm[44]=64;ne[44]=1;
 base[45]=212674;n[45]=18692;nw[45]=18432;nb[45]=64;nm[45]=64;ne[45]=2;
 base[46]=231366;n[46]=18690;nw[46]=18432;nb[46]=64;nm[46]=64;ne[46]=1;
 base[47]=250056;n[47]=18692;nw[47]=18432;nb[47]=64;nm[47]=64;ne[47]=2;
 base[48]=268748;n[48]=18690;nw[48]=18432;nb[48]=64;nm[48]=64;ne[48]=1;
 base[49]=287438;n[49]=18692;nw[49]=18432;nb[49]=64;nm[49]=64;ne[49]=2;
 base[50]=306130;n[50]=18690;nw[50]=18432;nb[50]=64;nm[50]=64;ne[50]=1;
 base[51]=324820;n[51]=18692;nw[51]=18432;nb[51]=64;nm[51]=64;ne[51]=2;
 base[52]=343512;n[52]=18690;nw[52]=18432;nb[52]=64;nm[52]=64;ne[52]=1;
 base[53]=362202;n[53]=18692;nw[53]=18432;nb[53]=64;nm[53]=64;ne[53]=2;
 base[54]=380894;n[54]=18690;nw[54]=18432;nb[54]=64;nm[54]=64;ne[54]=1;
 base[55]=399584;n[55]=18692;nw[55]=18432;nb[55]=64;nm[55]=64;ne[55]=2;
 base[56]=418276;n[56]=18690;nw[56]=18432;nb[56]=64;nm[56]=64;ne[56]=1;
 base[57]=436966;n[57]=342;nw[57]=320;nb[57]=10;nm[57]=0;ne[57]=1;
 for(i=0;i<437308;i=i+1)if($isunknown(golden[i])||$isunknown(d.mem[i]))$fatal(1,"Missing memory word %0d",i);
 repeat(5)@(negedge clk);rst=0;wait(ready);
 for(r=0;r<58;r=r+1)begin
 @(negedge clk);id=r;seen=0;start=1;@(negedge clk);start=0;wait(done);@(negedge clk);#1;
 if(error||seen!=nw[r]+nb[r]+nm[r]+ne[r])$fatal(1,"Record failed %0d seen %0d",r,seen);
 for(i=0;i<n[r];i=i+1)begin @(negedge clk);ra=i;@(posedge clk);#1;if(q!==golden[base[r]+i])$fatal(1,"BRAM mismatch %0d %0d",r,i);end
 total=total+n[r];$display("PASS record %0d: %0d words, %0d decoded parameters",r,n[r],seen);
 end
 @(negedge clk);id=63;start=1;@(negedge clk);start=0;if(!done||!error||busy)$fatal(1,"Invalid ID not rejected");
 $display("PASS: all 58 records; %0d BRAM words; %0d decoded parameters; zero mismatches",total,decoded);$finish;
 end
 initial begin #1000000000;$fatal(1,"Watchdog");end
endmodule
