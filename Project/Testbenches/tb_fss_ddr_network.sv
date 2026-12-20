`timescale 1ns/1ps
module tb_fss_ddr_network;
 parameter integer NUM_IMAGES=5;
 parameter integer NUM_PE=16;
 reg clk=0,ui_clk=0,rst=1,start=0,img_we=0;always #10 clk=~clk;always #6.25 ui_clk=~ui_clk;
 reg [11:0] img_addr=0;reg [7:0] img_data=0;
 wire busy,done,error,valid,ready,rv,fault,cal,ack,cen,wen,oen,ub,lb,fv,gv,lv;
 wire [25:0] req_addr;wire [26:0] a;wire [15:0] rd,dqi,dqo;wire [63:0] cycles;
 wire [4:0] fs;wire [13:0] fa;wire [7:0] fd,gd;wire [5:0] ga;wire [3:0] la,pred;wire signed [31:0] logits;
 fss_ddr_network #(.NUM_PE(NUM_PE)) dut(.clk(clk),.rst(rst),.start(start),.img_we(img_we),.img_addr(img_addr),.img_data(img_data),.busy(busy),.done(done),.error(error),.predicted_class(pred),.cycles(cycles),.req_valid(valid),.req_addr(req_addr),.req_ready(ready),.rsp_valid(rv),.rsp_data(rd),.master_fault(fault),.feature_valid(fv),.feature_stage(fs),.feature_addr(fa),.feature_data(fd),.gap_valid(gv),.gap_addr(ga),.gap_data(gd),.logit_valid(lv),.logit_addr(la),.logit_data(logits));
 ddr_word_master m(.clk(clk),.rst(rst),.calib_i(cal),.ram_ack_i(ack),.ram_dq_o(dqo),.req_valid(valid),.req_write(1'b0),.req_addr(req_addr),.req_data(16'd0),.req_ready(ready),.rsp_valid(rv),.rsp_data(rd),.fault(fault),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb));
 ram2ddr_model #(.DEPTH(437308)) d(.ui_clk(ui_clk),.rst(rst),.stall(1'b0),.ram_a(a),.ram_dq_i(dqi),.ram_cen(cen),.ram_wen(wen),.ram_oen(oen),.ram_ub(ub),.ram_lb(lb),.calib_o(cal),.ram_ack_o(ack),.ram_dq_o(dqo));
 reg [7:0] images[0:15359],stem[0:81919],blocks[0:1290239],gap_ref[0:319];reg [31:0] logit_ref[0:49];
 integer img,i,b,c,pixels,offset,idx,fcnt=0,gcnt=0,lcnt=0,expected_stage=0,stage_count=0,expected_class;
 reg [7:0] exp;
 always @(negedge clk) if(!rst)begin
  if(error||fault)$fatal(1,"Network error image=%0d record=%0d",img,dut.rid);
  if(fv)begin
   if(fs!==expected_stage[4:0]||fa!==stage_count[13:0])$fatal(1,"Unexpected feature sequence stage=%0d addr=%0d",fs,fa);
   b=fs-1;c=(fs<=9)?16:(fs<=18)?32:64;pixels=(fs<=9)?1024:(fs<=18)?256:64;
   idx=(fa%c)*pixels+fa/c;
   if(fs==0)exp=stem[img*16384+idx];else begin offset=(b<9)?b*16384:(b<18)?147456+(b-9)*8192:221184+(b-18)*4096;exp=blocks[img*258048+offset+idx];end
   if($isunknown(exp)||fd!==exp)$fatal(1,"Feature mismatch image=%0d stage=%0d HWC=%0d got=%h expected=%h",img,fs,fa,fd,exp);
   fcnt=fcnt+1;stage_count=stage_count+1;
   if(stage_count==c*pixels)begin $display("PASS image %0d stage %0d: %0d feature values; cycles=%0d",img,fs,stage_count,cycles);expected_stage=expected_stage+1;stage_count=0;end
  end
  if(gv)begin if(ga!==gcnt[5:0]||$isunknown(gap_ref[img*64+ga])||gd!==gap_ref[img*64+ga])$fatal(1,"GAP mismatch image=%0d ch=%0d got=%h expected=%h",img,ga,gd,gap_ref[img*64+ga]);gcnt=gcnt+1;end
  if(lv)begin if(la!==lcnt[3:0]||$isunknown(logit_ref[img*10+la])||logits!==logit_ref[img*10+la])$fatal(1,"Logit mismatch image=%0d class=%0d got=%h expected=%h",img,la,logits,logit_ref[img*10+la]);lcnt=lcnt+1;end
 end
 localparam ROOT="C:/Users/samas/Downloads/ResNet56_Project/FullSystem/memory/resnet56_all5/full_system/";
 initial begin
  if(NUM_IMAGES<1||NUM_IMAGES>5)$fatal(1,"NUM_IMAGES must be 1..5");
  $readmemh("C:/Users/samas/Downloads/ResNet56_Project/FullSystem/memory/ddr_packed/ddr_image.mem",d.mem);
  $readmemh({ROOT,"input_images.mem"},images);$readmemh({ROOT,"stem_outputs.mem"},stem);$readmemh({ROOT,"block_outputs.mem"},blocks);$readmemh({ROOT,"expected_gap_inputs.mem"},gap_ref);$readmemh({ROOT,"expected_logits.mem"},logit_ref);
  repeat(5)@(negedge clk);rst=0;wait(ready);
  for(img=0;img<NUM_IMAGES;img=img+1)begin
   @(negedge clk);fcnt=0;gcnt=0;lcnt=0;expected_stage=0;stage_count=0;
   for(i=0;i<3072;i=i+1)begin img_we=1;img_addr=i;img_data=images[img*3072+(i%3)*1024+i/3];if($isunknown(img_data))$fatal(1,"Missing input image");@(negedge clk);end
   img_we=0;start=1;@(negedge clk);start=0;wait(done);@(negedge clk);#1;
   expected_class=0;for(i=1;i<10;i=i+1)if($signed(logit_ref[img*10+i])>$signed(logit_ref[img*10+expected_class]))expected_class=i;
   if(error||fcnt!=274432||expected_stage!=28||gcnt!=64||lcnt!=10||pred!==expected_class[3:0])$fatal(1,"Incomplete inference image=%0d features=%0d gap=%0d logits=%0d pred=%0d",img,fcnt,gcnt,lcnt,pred);
   $display("PASS full image %0d: 274432 feature values, 64 GAP values, 10 logits, class=%0d cycles=%0d",img,pred,cycles);
  end
  $display("ALL %0d FULL NETWORK IMAGES PASSED",NUM_IMAGES);$finish;
 end
 // 2 billion core cycles per image watchdog, counted without delay overflow.
 always @(posedge clk)if(!rst&&busy&&cycles>64'd2000000000)$fatal(1,"Inference watchdog");
endmodule
