// Requantizer: the one output pipeline behind the processing elements. It turns a finished sum
// into an INT8 value, and every INT8 engine uses it.
//
//   y = saturate to -128..127 (sum >>> shift),   then max(y, 0) if relu is set
//
// The sum already contains the start value of its output (bias + 2^(shift-1), written by the
// model compiler), so the shift rounds to nearest and no rounding logic is needed here.
//
// Two variants, chosen by ADD, give the same result in the same clock:
//
//   ADD = 0  The PEs were loaded with the start value (mac_acc). The sum is read as it is.
//   ADD = 1  The PEs started from zero (mac_pair). The start value arrives from the parameter
//            memory one clock after the request and is added here.
//
//   clock k     in_v, in_lane (the engine presents the parameter index in the same clock)
//   clock k+1   ADD = 1: the sum is in acc_q, the parameter word is at `param`
//               ADD = 0: the PE's accumulator is complete in this clock
//   clock k+2   t_q = the sum with its start value
//   clock k+3   sh_q = the sum shifted
//   clock k+4   out_v, out_lane, y, acc
//
// The shift and the saturation are in separate stages. In one stage they were the slowest path
// of every INT8 bitstream: a five-level shifter followed by a comparison over all upper bits.
//
// wrap16 replaces the sum by its low 16 bits, sign-extended. That is what a 16-bit accumulator
// would hold, and it exists to show the result of an accumulator that is too narrow.
//
// shift, relu and wrap16 are constant during a layer. They are registered here to keep the
// multiplexer that selects the engine out of the path through the shifter.
module requant_unit #(
  parameter int N     = 8,       // accumulators: 8, or 16 with dual 8x8 PEs (lane = {image, PE})
  parameter int ACC_W = 32,      // width of an accumulator
  parameter bit ADD   = 1'b0
) (
  input  logic               clk,
  input  logic               rst_n,
  input  logic               in_v,
  input  logic [3:0]         in_lane,
  input  logic [ACC_W*N-1:0] pe_acc,
  input  logic [31:0]        param,
  input  logic [4:0]         shift,
  input  logic               relu,
  input  logic               wrap16,
  output logic               out_v,
  output logic [3:0]         out_lane,
  output logic signed [7:0]  y,
  output logic signed [31:0] acc         // the sum that y was made from
);
  localparam int LW = (N > 8) ? 4 : 3;
  localparam logic signed [ACC_W-1:0] Y_MAX = 127, Y_MIN = -128;
  logic                    v1, v2, v3;
  logic [3:0]              l1, l2, l3;
  logic signed [ACC_W-1:0] t_q, t_d, t_out, sh_q;
  logic signed [7:0]       yc;
  logic [4:0]              shift_r;
  logic                    relu_r, wrap_r;

  // the sum with its start value, ready in clock k+1
  logic signed [ACC_W-1:0] t;
  if (ADD) begin : g_add
    logic signed [ACC_W-1:0] acc_q;
    wire [LW-1:0] sel = in_lane[LW-1:0];
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n)    acc_q <= '0;
      else if (in_v) acc_q <= pe_acc[ACC_W*sel +: ACC_W];
    assign t = acc_q + param[ACC_W-1:0];
  end else begin : g_read
    wire [LW-1:0] sel = l1[LW-1:0];
    assign t = pe_acc[ACC_W*sel +: ACC_W];
  end

  always_comb begin
    if      (sh_q > Y_MAX) yc = 8'sd127;
    else if (sh_q < Y_MIN) yc = -8'sd128;
    else                   yc = sh_q[7:0];
    if (relu_r && yc < 0) yc = 8'sd0;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; out_v <= 1'b0;
      l1 <= '0; l2 <= '0; l3 <= '0; out_lane <= '0;
      t_q <= '0; t_d <= '0; t_out <= '0; sh_q <= '0; y <= '0; shift_r <= '0; relu_r <= 1'b0; wrap_r <= 1'b0;
    end else begin
      shift_r <= shift; relu_r <= relu; wrap_r <= wrap16;
      v1 <= in_v;  l1 <= in_lane;
      v2 <= v1;    l2 <= l1;
      t_q <= wrap_r ? ACC_W'($signed(t[15:0])) : t;
      v3 <= v2;    l3 <= l2;
      sh_q  <= t_q >>> shift_r;
      t_d   <= t_q;
      out_v <= v3; out_lane <= l3;
      y     <= yc;
      t_out <= t_d;
    end
  end
  assign acc = 32'(t_out);
endmodule
