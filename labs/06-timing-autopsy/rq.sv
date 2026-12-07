// Lab 6: a requantizer in one stage. It computes the right values, and it is slow.
//
//   t = the sum of the lane named by in_lane + the start value `param`
//   t = its low 16 bits, sign-extended, if wrap16 is set
//   s = t >>> shift
//   y = s saturated to -128..127, then max(y, 0) if relu is set
//
// Every input is valid in the clock in which in_v is high, and only then. A new sum can be
// requested in every clock. out_v, out_lane and y follow a fixed number of clocks later.
module rq (
  input  logic               clk,
  input  logic               rst_n,
  input  logic               in_v,
  input  logic [3:0]         in_lane,
  input  logic [16*32-1:0]   pe_acc,      // sixteen sums of 32 bits, lane L in bits 32*L+31 .. 32*L
  input  logic [31:0]        param,
  input  logic [4:0]         shift,
  input  logic               relu,
  input  logic               wrap16,
  output logic               out_v,
  output logic [3:0]         out_lane,
  output logic signed [7:0]  y
);
  logic signed [31:0] t, w, s;
  logic signed [7:0]  yc;

  always_comb begin
    t = $signed(pe_acc[32*in_lane +: 32]) + $signed(param);
    w = wrap16 ? 32'($signed(t[15:0])) : t;
    s = w >>> shift;
    if      (s > 32'sd127)  yc = 8'sd127;
    else if (s < -32'sd128) yc = -8'sd128;
    else                    yc = s[7:0];
    if (relu && yc < 0) yc = 8'sd0;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      out_v <= 1'b0; out_lane <= '0; y <= '0;
    end else begin
      out_v    <= in_v;
      out_lane <= in_lane;
      y        <= yc;
    end
  end
endmodule
