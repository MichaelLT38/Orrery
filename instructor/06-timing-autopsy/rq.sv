// Lab 6, a solution: the requantizer in four stages, one operation per stage.
//
//   clock k     in_v: the sum of the lane is selected and stored with the other inputs
//   clock k+1   the start value is added, and the low 16 bits are taken if wrap16 is set
//   clock k+2   the shift
//   clock k+3   saturation and ReLU
//   clock k+4   out_v, out_lane, y
//
// The cuts are where the autopsy of the one-stage form shows its three long parts: the carry
// chain of the adder, the five levels of the shifter, and the comparison over the upper bits.
module rq (
  input  logic               clk,
  input  logic               rst_n,
  input  logic               in_v,
  input  logic [3:0]         in_lane,
  input  logic [16*32-1:0]   pe_acc,
  input  logic [31:0]        param,
  input  logic [4:0]         shift,
  input  logic               relu,
  input  logic               wrap16,
  output logic               out_v,
  output logic [3:0]         out_lane,
  output logic signed [7:0]  y
);
  logic               v1, v2, v3;
  logic [3:0]         l1, l2, l3;
  logic [4:0]         sh1, sh2;
  logic               relu1, relu2, relu3, wrap1;
  logic signed [31:0] a1, p1, t2, s3;
  logic signed [7:0]  yc;

  wire signed [31:0] t = a1 + p1;

  always_comb begin
    if      (s3 > 32'sd127)  yc = 8'sd127;
    else if (s3 < -32'sd128) yc = -8'sd128;
    else                     yc = s3[7:0];
    if (relu3 && yc < 0) yc = 8'sd0;
  end

  // the valid bits are reset; the data registers need no reset, because nothing reads them
  // without the valid bit
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; out_v <= 1'b0;
    end else begin
      v1 <= in_v; v2 <= v1; v3 <= v2; out_v <= v3;
    end
  end
  always_ff @(posedge clk) begin
    a1 <= $signed(pe_acc[32*in_lane +: 32]); p1 <= $signed(param);
    sh1 <= shift; relu1 <= relu; wrap1 <= wrap16; l1 <= in_lane;

    t2 <= wrap1 ? 32'($signed(t[15:0])) : t;
    sh2 <= sh1; relu2 <= relu1; l2 <= l1;

    s3 <= t2 >>> sh2;
    relu3 <= relu2; l3 <= l2;

    y <= yc;
    out_lane <= l3;
  end
endmodule
