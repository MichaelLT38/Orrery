// Unit test of matvec_unit at the engine port (tb/eng/eng_bench.sv): random layers against a
// reference model, without the link.
//
// Checks every output byte, every sum in the trace memory, and the run time: a layer of G groups
// with n inputs takes G * (n + 19) + 6 clocks from the start clock to the done clock (8 more per
// group in dual mode).
//
// The test runs twice: tb_eng_matvec uses PEs that are loaded with the start value (mac_acc), and
// tb_eng_matvec_pair uses dual 8x8 PEs with logic-cell accumulators (mac_pair), where it also
// checks dual mode. The engine is the same in both.
`timescale 1ns/1ps
module tb_eng_matvec #(
  parameter bit PAIR = 1'b0
);
  import orrery_pkg::*;
  import eng_pkg::*;
  eng_bench #(.ENGINE(ENG_MATVEC), .HAS_DUAL(PAIR)) b ();
  int errors = 0;
  int layers = 0;

  function automatic op_matvec_t operands(bit relu, bit dual, bit acc16, bit flip, int dst, int src, int shift,
                                          int n_in, int w_base, int n_groups, int param_base);
    op_matvec_t op = '0;
    op.relu       = relu;
    op.dual       = dual;
    op.acc16      = acc16;
    op.flip       = flip;
    op.dst        = 8'(dst);
    op.src        = 8'(src);
    op.shift      = 8'(shift);
    op.n_in       = 16'(n_in);
    op.w_row      = 16'(w_base);
    op.n_groups   = 8'(n_groups);
    op.param_base = 16'(param_base);
    return op;
  endfunction

  // One layer. Single image: src and dst are buffer ids (1 = A, 2 = B). Dual: image 1 is in A and
  // image 2 in B, read at offset 0 and written at offset 1024, or the other way round with flip.
  task automatic check(string what, bit relu, bit acc16, bit dual, bit flip, int src, int dst, int shift,
                       int n_in, int w_base, int n_groups, int param_base);
    int clocks, bad = 0, want_clocks;
    bit has_result;
    logic [15:0] result;
    int n_img = dual ? 2 : 1;
    // in dual mode the engine does not use src and dst; legal values are passed all the same
    int src_op = dual ? 1 : src, dst_op = dual ? 2 : dst;
    int roff  = (dual && flip)  ? 1024 : 0;
    int woff  = (dual && !flip) ? 1024 : 0;
    int exp_y   [2][256];
    int exp_sum [256];
    for (int img = 0; img < n_img; img++)
      for (int g = 0; g < n_groups; g++) for (int L = 0; L < 8; L++) begin
        longint sum = b.P[param_base + 8*g + L];               // the start value
        for (int i = 0; i < n_in; i++) begin
          int x = dual ? (img ? b.B[roff + i] : b.A[roff + i]) : (src == 2 ? b.B[i] : src == 3 ? b.S[i] : b.A[i]);
          sum += longint'($signed(b.W[w_base + g * n_in + i][8*L +: 8])) * x;
        end
        sum = b.wrap(sum, acc16);                              // what the accumulator holds
        if (img == 0) exp_sum[8*g + L] = int'(sum);
        exp_y[img][8*g + L] = b.requant(sum, shift, relu);
      end
    b.run(operands(relu, dual, acc16, flip, dst_op, src_op, shift, n_in, w_base, n_groups, param_base), clocks, has_result, result);
    if (b.refused) begin bad++; $error("%s: the engine refused legal operands", what); end
    for (int img = 0; img < n_img; img++)
      for (int k = 0; k < 8 * n_groups; k++) begin
        int got = dual ? (img ? b.B[woff + k] : b.A[woff + k]) : (dst == 2 ? b.B[k] : b.A[k]);
        if (got !== exp_y[img][k]) begin
          bad++; if (bad <= 3) $error("%s: image %0d y[%0d] = %0d, expected %0d", what, img + 1, k, got, exp_y[img][k]);
        end
      end
    for (int k = 0; k < 8 * n_groups; k++)
      if (b.T[k] !== exp_sum[k]) begin bad++; if (bad <= 3) $error("%s: trace[%0d] = %0d, expected %0d", what, k, b.T[k], exp_sum[k]); end
    if (has_result) begin bad++; $error("%s: MATVEC reported a result", what); end
    want_clocks = n_groups * ((n_in == 0 ? 1 : n_in + 3) + 8 + (dual ? 16 : 8)) + 6;
    if (clocks != want_clocks) begin bad++; $error("%s: %0d clocks, expected %0d", what, clocks, want_clocks); end
    errors += bad; layers++;
  endtask

  // new random contents for the weights a layer reads, both buffers and the start values it uses
  task automatic randomize_memories(int w_base, int rows, bit nonneg_inputs, int param_base, int n_out);
    for (int r = 0; r < rows; r++) b.W[w_base + r] = {$urandom, $urandom};
    for (int i = 0; i < 2048; i++) begin
      b.A[i] = nonneg_inputs ? 8'($urandom_range(0, 127)) : 8'($urandom);
      b.B[i] = nonneg_inputs ? 8'($urandom_range(0, 127)) : 8'($urandom);
    end
    for (int k = 0; k < n_out; k++) b.P[param_base + k] = $urandom_range(0, 400000) - 200000;
  endtask

  initial begin
    foreach (b.P[i]) b.P[i] = '0;
    foreach (b.W[i]) b.W[i] = '0;
    foreach (b.T[i]) b.T[i] = '0;

    // the two layers of the MNIST network, by shape
    randomize_memories(0, 784 * 8, 1, 0, 64);
    check("784 x 64, A to B, relu, shift 11",  1, 0, 0, 0, 1, 2, 11, 784, 0, 8, 0);
    randomize_memories(6272, 64 * 2, 1, 64, 16);
    check("64 x 16, B to A, shift 8",          0, 0, 0, 0, 2, 1, 8, 64, 6272, 2, 64);

    // corners
    randomize_memories(100, 1 * 1, 0, 10, 8);
    check("one input, one group",              0, 0, 0, 0, 1, 2, 3, 1, 100, 1, 10);
    check("shift 0",                           0, 0, 0, 0, 1, 2, 0, 1, 100, 1, 10);
    check("no inputs: the start values alone", 0, 0, 0, 0, 1, 2, 9, 0, 100, 2, 10);
    randomize_memories(200, 2047 * 1, 0, 20, 8);
    check("2047 inputs",                       1, 0, 0, 0, 1, 2, 14, 2047, 200, 1, 20);
    randomize_memories(3000, 9 * 32, 0, 0, 256);
    check("32 groups (256 outputs), 9 inputs", 1, 0, 0, 0, 2, 1, 5, 9, 3000, 32, 0);
    check("shift 31",                          0, 0, 0, 0, 2, 1, 31, 9, 3000, 2, 0);
    check("shift 1: every output saturates",   0, 0, 0, 0, 2, 1, 1, 9, 3000, 2, 0);
    randomize_memories(16383 - 39, 20 * 2, 0, 0, 16);
    check("weights at the end of the memory",  1, 0, 0, 0, 1, 2, 9, 20, 16383 - 39, 2, 0);
    randomize_memories(0, 784 * 2, 1, 0, 16);
    check("16-bit accumulators (acc16)",       1, 1, 0, 0, 1, 2, 11, 784, 0, 2, 0);

    // the largest sums a 784-input layer can produce: 25 bits. They fit the 32-bit accumulator of
    // mac_acc. A 24-bit mac_pair wraps, and the reference wraps with it.
    for (int r = 0; r < 784; r++) b.W[r] = {4{16'h7F80}};      // lanes alternate between -128 and 127
    for (int i = 0; i < 2048; i++) begin b.A[i] = -128; b.B[i] = 127; end
    check("largest sums, inputs -128",         0, 0, 0, 0, 1, 2, 16, 784, 0, 1, 0);
    check("largest sums, inputs 127",          0, 0, 0, 0, 2, 1, 16, 784, 0, 1, 0);

    // random layers
    for (int n = 0; n < 60; n++) begin
      automatic int n_in = $urandom_range(1, 300), groups = $urandom_range(1, 6), w_base = $urandom_range(0, 14000);
      automatic int param_base = $urandom_range(0, 200), src = $urandom_range(1, 2);
      randomize_memories(w_base, n_in * groups, $urandom_range(0, 1), param_base, 8 * groups);
      check($sformatf("random layer %0d (%0d inputs, %0d groups)", n, n_in, groups),
            $urandom_range(0, 1), $urandom_range(0, 7) == 0, 0, 0, src, 3 - src, $urandom_range(0, 16), n_in, w_base, groups, param_base);
    end

    // a layer that reads the input staging buffer
    for (int i = 0; i < 1024; i++) b.S[i] = 8'($urandom_range(0, 127));
    randomize_memories(500, 100 * 2, 1, 30, 16);
    check("100 x 16 from staging",             1, 0, 0, 0, 3, 2, 9, 100, 500, 2, 30);
    // parameters above index 255
    for (int k = 0; k < 16; k++) b.P[400 + k] = $urandom_range(0, 400000) - 200000;
    check("parameters at index 400",           1, 0, 0, 0, 1, 2, 9, 100, 500, 2, 400);

    // illegal operands: refused in the clock after start, nothing written
    b.expect_refusal("no groups",              operands(0, 0, 0, 0, 2, 1, 5, 10, 0, 0, 0), errors);
    b.expect_refusal("shift 32",               operands(0, 0, 0, 0, 2, 1, 32, 10, 0, 1, 0), errors);
    b.expect_refusal("source 0",               operands(0, 0, 0, 0, 2, 0, 5, 10, 0, 1, 0), errors);
    b.expect_refusal("source 4",               operands(0, 0, 0, 0, 2, 4, 5, 10, 0, 1, 0), errors);
    b.expect_refusal("destination 0",          operands(0, 0, 0, 0, 0, 1, 5, 10, 0, 1, 0), errors);
    b.expect_refusal("destination 3",          operands(0, 0, 0, 0, 3, 1, 5, 10, 0, 1, 0), errors);
    b.expect_refusal("source = destination",   operands(0, 0, 0, 0, 1, 1, 5, 10, 0, 1, 0), errors);
    b.expect_refusal("start values past index 511", operands(0, 0, 0, 0, 2, 1, 5, 10, 0, 2, 500), errors);
    b.expect_refusal("more inputs than a buffer holds", operands(0, 0, 0, 0, 2, 1, 5, 2049, 0, 1, 0), errors);
    b.expect_refusal("more inputs than a staging bank holds", operands(0, 0, 0, 0, 2, 3, 5, 1025, 0, 1, 0), errors);
    b.expect_refusal("weight row 16384",        operands(0, 0, 0, 0, 2, 1, 5, 10, 16384, 1, 0), errors);
    if (PAIR) b.expect_refusal("dual mode with more inputs than half a buffer", operands(0, 1, 0, 0, 2, 1, 5, 1025, 0, 1, 0), errors);
    if (!PAIR) b.expect_refusal("dual mode without dual PEs", operands(0, 1, 0, 0, 2, 1, 5, 10, 0, 1, 0), errors);

    // dual mode: two images in one pass
    if (PAIR) begin
      randomize_memories(0, 784 * 8, 1, 0, 64);
      check("dual 784 x 64, relu, shift 11",   1, 0, 1, 0, 0, 0, 11, 784, 0, 8, 0);
      randomize_memories(6272, 64 * 2, 1, 64, 16);
      check("dual 64 x 16, flip, shift 8",     0, 0, 1, 1, 0, 0, 8, 64, 6272, 2, 64);
      check("dual, 16-bit accumulators",       1, 1, 1, 0, 0, 0, 8, 64, 6272, 2, 64);
      for (int n = 0; n < 30; n++) begin
        automatic int n_in = $urandom_range(1, 300), groups = $urandom_range(1, 6), w_base = $urandom_range(0, 14000);
        automatic int param_base = $urandom_range(0, 200);
        randomize_memories(w_base, n_in * groups, $urandom_range(0, 1), param_base, 8 * groups);
        check($sformatf("random dual layer %0d (%0d inputs, %0d groups)", n, n_in, groups),
              $urandom_range(0, 1), $urandom_range(0, 7) == 0, 1, $urandom_range(0, 1), 0, 0, $urandom_range(0, 16), n_in, w_base, groups, param_base);
      end
    end

    $display("  %0d layers checked and %0d illegal operands refused on %s", layers, b.refusals,
             PAIR ? "mac_pair (logic-cell accumulators)" : "mac_acc (MAC16 accumulators)");
    if (errors == 0) $display("TB_ENG_MATVEC PASS"); else $display("TB_ENG_MATVEC FAIL (%0d errors)", errors);
    $finish;
  end
endmodule

module tb_eng_matvec_pair;
  tb_eng_matvec #(.PAIR(1'b1)) t ();
endmodule
