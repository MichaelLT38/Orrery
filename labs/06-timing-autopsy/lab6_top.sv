// Lab 6: the requantizer on the chip, between registers. Do not change this file.
//
// The bench gives the requantizer new inputs in every clock, all from flip-flops, and folds its
// outputs into a register of 16 bits, of which one bit goes to a pin. Every path through the
// requantizer therefore begins and ends at a flip-flop, and the build tools can remove none of
// it. The values are pseudo-random. This bitstream is made to be analysed, and loading it shows
// nothing.
module lab6_top (
  output wire sig_out
);
  logic clk;
  HSOSC #(.CLKHF_DIV("0b00")) u_osc (.CLKHFPU(1'b1), .CLKHFEN(1'b1), .CLKHF(clk));

  logic [3:0] por_cnt = 4'd0;
  always_ff @(posedge clk) if (!por_cnt[3]) por_cnt <= por_cnt + 1'b1;
  wire rst_n = por_cnt[3];

  // a 32-bit shift register with feedback: a new pseudo-random word in every clock
  logic [31:0] lfsr = 32'h0000_0001;
  always_ff @(posedge clk) lfsr <= {lfsr[30:0], 1'b0} ^ (lfsr[31] ? 32'h04C1_1DB7 : 32'd0);

  // sixteen sums, each handed on to the next lane in every clock
  (* syn_srlstyle = "registers" *) logic [31:0] acc [16];
  logic [31:0] param;
  logic [4:0]  shift;
  logic [3:0]  lane;
  logic        relu, wrap16, in_v;
  always_ff @(posedge clk) begin
    acc[0] <= lfsr ^ {acc[15][15:0], acc[15][31:16]};
    for (int i = 1; i < 16; i++) acc[i] <= acc[i-1];
    param  <= {param[30:0], param[31]} ^ lfsr;
    shift  <= lfsr[4:0];
    relu   <= lfsr[9];
    wrap16 <= lfsr[13] & lfsr[21];
    lane   <= lane + 4'd1;
    in_v   <= lfsr[17] | lfsr[3];
  end
  logic [16*32-1:0] pe_acc;
  always_comb for (int i = 0; i < 16; i++) pe_acc[32*i +: 32] = acc[i];

  logic              out_v;
  logic [3:0]        out_lane;
  logic signed [7:0] y;
  rq u_rq (.clk, .rst_n, .in_v, .in_lane (lane), .pe_acc, .param, .shift, .relu, .wrap16, .out_v, .out_lane, .y);

  logic [15:0] sig;
  always_ff @(posedge clk) sig <= {sig[14:0], sig[15]} ^ {3'd0, out_v, out_lane, y};
  assign sig_out = sig[15];
endmodule
