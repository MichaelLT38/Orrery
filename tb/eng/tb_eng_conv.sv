// Unit test of conv_unit at the engine port (tb/eng/eng_bench.sv): random 3x3 convolutions with
// requantization, ReLU and optional 2x2 max-pooling against a reference model, for several image
// sizes. Checks every output byte. The run time must be 10 clocks per output position plus a
// fixed number of clocks that does not depend on the image size. Illegal operands must be refused.
//
// The test runs twice: tb_eng_conv uses PEs that are loaded with the start value (mac_acc), and
// tb_eng_conv_pair uses PEs with logic-cell accumulators (mac_pair). The engine is the same in both.
`timescale 1ns/1ps
module tb_eng_conv #(
  parameter bit PAIR = 1'b0
);
  import orrery_pkg::*;
  import eng_pkg::*;
  eng_bench #(.ENGINE(ENG_CONV), .HAS_DUAL(PAIR)) b ();
  int errors = 0;
  int fixed_clocks = -1;

  function automatic op_conv_t operands(bit relu, bit pool, int dst, int src, int shift, int in_w, int in_h, int w_base, int param_base);
    op_conv_t op = '0;
    op.relu       = relu;
    op.pool       = pool;
    op.dst        = 8'(dst);
    op.src        = 8'(src);
    op.shift      = 8'(shift);
    op.in_w       = 8'(in_w);
    op.in_h       = 8'(in_h);
    op.w_row      = 16'(w_base);
    op.param_base = 16'(param_base);
    return op;
  endfunction

  // pool = 1: the output is the largest value of each 2x2 block. pool = 0: every position.
  task automatic check(string what, bit relu, bit nonneg, int shift, int iw, int ih, int w_base, int param_base, bit pool = 1);
    int ow = iw - 2, oh = ih - 2, pw = pool ? ow / 2 : ow, ph = pool ? oh / 2 : oh;
    int clocks, bad = 0;
    bit has_result;
    logic [15:0] result;
    int pooled [2048];
    // new image in A, kernel rows and start values
    for (int i = 0; i < iw * ih; i++) b.A[i] = nonneg ? 8'($urandom_range(0, 127)) : 8'($urandom);
    for (int t = 0; t < 9; t++) b.W[w_base + t] = {$urandom, $urandom};      // row t, lane c = weight t of channel c
    for (int c = 0; c < 8; c++) b.P[param_base + c] = $urandom_range(0, 20000) - 10000;
    for (int i = 0; i < 2048; i++) begin b.B[i] = 8'sh55; pooled[i] = -1000; end
    // reference: tap t of the window is at (t / 3, t % 3)
    for (int y = 0; y < oh; y++) for (int x = 0; x < ow; x++) for (int c = 0; c < 8; c++) begin
      longint sum = b.P[param_base + c];                                    // the start value
      int v, k;
      for (int t = 0; t < 9; t++)
        sum += longint'($signed(b.W[w_base + t][8*c +: 8])) * longint'(b.A[(y + t / 3) * iw + x + t % 3]);
      v = b.requant(b.wrap(sum, 0), shift, relu);
      k = pool ? ((y / 2) * pw + x / 2) * 8 + c : (y * pw + x) * 8 + c;     // height, width, channel
      if (v > pooled[k]) pooled[k] = v;
    end
    b.run(operands(relu, pool, 2, 1, shift, iw, ih, w_base, param_base), clocks, has_result, result);
    if (b.refused) begin bad++; $error("%s: the engine refused legal operands", what); end
    for (int k = 0; k < ph * pw * 8; k++)
      if (b.B[k] !== pooled[k]) begin bad++; if (bad <= 3) $error("%s: output[%0d] = %0d, expected %0d", what, k, b.B[k], pooled[k]); end
    if (ph * pw * 8 < 2048 && b.B[ph * pw * 8] !== 8'sh55) begin bad++; $error("%s: wrote past the end of the output", what); end
    if (has_result) begin bad++; $error("%s: CONV reported a result", what); end
    if (fixed_clocks < 0) fixed_clocks = clocks - 10 * ow * oh;
    if (clocks - 10 * ow * oh != fixed_clocks) begin
      bad++; $error("%s: %0d clocks = 10 per position + %0d, expected + %0d", what, clocks, clocks - 10 * ow * oh, fixed_clocks);
    end
    errors += bad;
  endtask

  initial begin
    foreach (b.P[i]) b.P[i] = '0;
    foreach (b.W[i]) b.W[i] = '0;
    check("28 x 28, relu, shift 9 (the MNIST layer)", 1, 1, 9, 28, 28, 0, 0);
    check("4 x 4: one pooled position",               1, 0, 6, 4, 4, 100, 8);
    check("6 x 8",                                    0, 0, 7, 6, 8, 200, 16);
    check("8 x 6",                                    1, 0, 7, 8, 6, 200, 16);
    check("32 x 10: the widest image",                1, 1, 9, 32, 10, 300, 100);
    check("30 x 30",                                  0, 1, 10, 30, 30, 16000, 200);
    check("shift 0, full-range pixels",               0, 0, 0, 6, 6, 400, 0);
    check("shift 2: outputs saturate",                1, 0, 2, 10, 10, 400, 0);
    for (int n = 0; n < 12; n++)
      check($sformatf("random size %0d", n), $urandom_range(0, 1), $urandom_range(0, 1), $urandom_range(3, 12),
            2 * $urandom_range(2, 16), 2 * $urandom_range(2, 12), $urandom_range(0, 16000), $urandom_range(0, 500));
    // without pooling: every position is written, and odd sizes are allowed
    check("no pool, 3 x 3: one position",             1, 0, 6, 3, 3, 100, 8, 0);
    check("no pool, 18 x 18: 2,048 output bytes",     1, 1, 9, 18, 18, 0, 0, 0);
    check("no pool, 7 x 5",                           0, 0, 7, 7, 5, 200, 16, 0);
    for (int n = 0; n < 6; n++)
      check($sformatf("no pool, random size %0d", n), $urandom_range(0, 1), $urandom_range(0, 1), $urandom_range(3, 12),
            $urandom_range(3, 17), $urandom_range(3, 17), $urandom_range(0, 16000), $urandom_range(0, 500), 0);

    // illegal operands: refused in the clock after start, nothing written
    b.expect_refusal("width 2",                 operands(1, 1, 2, 1, 9, 2, 8, 0, 0), errors);
    b.expect_refusal("width 34",                operands(1, 1, 2, 1, 9, 34, 8, 0, 0), errors);
    b.expect_refusal("height 2",                operands(1, 1, 2, 1, 9, 8, 2, 0, 0), errors);
    b.expect_refusal("height 64",               operands(1, 1, 2, 1, 9, 8, 64, 0, 0), errors);
    b.expect_refusal("pool with an odd width",  operands(1, 1, 2, 1, 9, 9, 8, 0, 0), errors);
    b.expect_refusal("pool with an odd height", operands(1, 1, 2, 1, 9, 8, 9, 0, 0), errors);
    b.expect_refusal("shift 32",                operands(1, 1, 2, 1, 32, 8, 8, 0, 0), errors);
    b.expect_refusal("source 0",                operands(1, 1, 2, 0, 9, 8, 8, 0, 0), errors);
    b.expect_refusal("destination 3",           operands(1, 1, 3, 1, 9, 8, 8, 0, 0), errors);
    b.expect_refusal("source = destination",    operands(1, 1, 2, 2, 9, 8, 8, 0, 0), errors);
    b.expect_refusal("start values past index 511", operands(1, 1, 2, 1, 9, 8, 8, 0, 505), errors);
    b.expect_refusal("weight rows past row 16383", operands(1, 1, 2, 1, 9, 8, 8, 16376, 0), errors);
    $display("  fixed part of the run time: %0d clocks; %0d illegal operands refused; on %s", fixed_clocks, b.refusals,
             PAIR ? "mac_pair (logic-cell accumulators)" : "mac_acc (MAC16 accumulators)");
    if (errors == 0) $display("TB_ENG_CONV PASS"); else $display("TB_ENG_CONV FAIL (%0d errors)", errors);
    $finish;
  end
endmodule

module tb_eng_conv_pair;
  tb_eng_conv #(.PAIR(1'b1)) t ();
endmodule
