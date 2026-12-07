// Lab 2: rescaling with a fixed-point multiplier. Write the body of this module.
//
//   p = acc * m0                                       (48 bits, exact)
//   q = floor((p + 2^(15 + shift)) / 2^(16 + shift))
//   y = saturate q to -128..127, then max(y, 0) if relu
//
// acc, m0, shift and relu are valid in the clock in which in_v is high. out_v is high for one
// clock, with y, at most 24 clocks later. No multiplication operator.
module rescale_fp (
  input  logic               clk,
  input  logic               rst_n,
  input  logic               in_v,
  input  logic signed [31:0] acc,
  input  logic [15:0]        m0,        // 32768 to 65535: the factor m0 / 65536
  input  logic [4:0]         shift,     // 0 to 15
  input  logic               relu,
  output logic               out_v,
  output logic signed [7:0]  y
);
  // your code

  assign out_v = 1'b0;
  assign y     = '0;
endmodule
