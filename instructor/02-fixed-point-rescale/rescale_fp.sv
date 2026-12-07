// Lab 2, a solution: the product by shift and add, one bit of m0 per clock.
//
//   clock 0        in_v: the operands are stored
//   clocks 1..16   bit k of m0 decides whether acc << k is added to the product
//   clock 17       the rounding constant is added and the sum is shifted
//   clock 18       clamp and ReLU; out_v
//
// The adder is 48 bits wide and is used for the product and, once more, for the rounding.
module rescale_fp (
  input  logic               clk,
  input  logic               rst_n,
  input  logic               in_v,
  input  logic signed [31:0] acc,
  input  logic [15:0]        m0,
  input  logic [4:0]         shift,
  input  logic               relu,
  output logic               out_v,
  output logic signed [7:0]  y
);
  logic signed [47:0] p;          // the product so far
  logic signed [47:0] a_sh;       // acc, shifted left once per clock
  logic [15:0]        m_sr;       // the bits of m0 that are still to come
  logic [3:0]         cnt;
  logic               busy, round_v, clamp_v;
  logic [4:0]         shift_q;
  logic               relu_q;
  logic signed [47:0] q;          // the rounded and shifted sum

  // one adder: the next term of the product, or the rounding constant after the last term
  wire signed [47:0] term = round_v ? (48'sd1 <<< (5'd15 + shift_q)) : (m_sr[0] ? a_sh : 48'sd0);
  wire signed [47:0] sum  = p + term;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      p <= '0; a_sh <= '0; m_sr <= '0; cnt <= '0; busy <= 1'b0; round_v <= 1'b0; clamp_v <= 1'b0;
      shift_q <= '0; relu_q <= 1'b0; q <= '0; out_v <= 1'b0; y <= '0;
    end else begin
      out_v   <= 1'b0;
      round_v <= 1'b0;
      clamp_v <= round_v;

      if (in_v) begin
        p       <= '0;
        a_sh    <= 48'(acc);                  // sign-extended
        m_sr    <= m0;
        cnt     <= '0;
        busy    <= 1'b1;
        shift_q <= shift;
        relu_q  <= relu;
      end else if (busy) begin
        p    <= sum;
        a_sh <= a_sh <<< 1;
        m_sr <= m_sr >> 1;
        cnt  <= cnt + 1'b1;
        if (cnt == 4'd15) begin busy <= 1'b0; round_v <= 1'b1; end
      end

      if (round_v) q <= sum >>> (5'd16 + shift_q);

      if (clamp_v) begin
        out_v <= 1'b1;
        if      (q > 48'sd127)       y <= 8'sd127;
        else if (q < -48'sd128)      y <= relu_q ? 8'sd0 : -8'sd128;
        else if (relu_q && q < 0)    y <= 8'sd0;
        else                         y <= q[7:0];
      end
    end
  end
endmodule
