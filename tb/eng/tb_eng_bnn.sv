// Unit test of xnor_unit at the engine port (tb/eng/eng_bench.sv): random binarized layers against
// a reference model.
//   hidden layer: bit n of the destination bit buffer = (popcount >= threshold); unused bits of a
//                 partial last row are 1; rows the layer does not reach keep their contents
//   output layer: score n = 2 * popcount + bias in the trace memory; the result is the argmax,
//                 lowest index first on a tie
// The run time must be one clock per weight row plus a fixed number of clocks.
`timescale 1ns/1ps
module tb_eng_bnn;
  import orrery_pkg::*;
  import eng_pkg::*;
  eng_bench #(.ENGINE(ENG_BNN)) b ();
  int errors = 0;
  int fixed_clocks = -1;

  function automatic op_bnn_t operands(bit mode, int src, int dst, int rows, int w_base, int n_out, int thr_base);
    op_bnn_t op = '0;
    op.out_layer  = mode;
    op.src        = 8'(src);
    op.dst        = 8'(dst);
    op.rows       = 8'(rows);
    op.w_row      = 16'(w_base);
    op.n_out      = 16'(n_out);
    op.param_base = 16'(thr_base);
    return op;
  endfunction

  function automatic int popcount64(logic [63:0] v);
    int c = 0;
    for (int i = 0; i < 64; i++) c += v[i];
    return c;
  endfunction

  task automatic check(string what, bit mode, bit src, int rows, int w_base, int n_out, int thr_base);
    bit dst = !src;
    int clocks, bad = 0, best = 0;
    bit has_result;
    logic [15:0] result;
    logic [63:0] exp_x [16];
    int score [256];
    // new inputs, weights, thresholds
    for (int r = 0; r < 16; r++) begin b.X[src][r] = {$urandom, $urandom}; b.X[dst][r] = 64'hA5A5_5A5A_0F0F_F0F0; exp_x[r] = 64'hA5A5_5A5A_0F0F_F0F0; end
    for (int r = 0; r < n_out * rows; r++) b.W[w_base + r] = {$urandom, $urandom};
    for (int n = 0; n < n_out; n++) b.P[thr_base + n] = mode ? ($urandom_range(0, 600) - 300) : ($urandom_range(0, 40) - 20 + 32 * rows);
    foreach (b.T[i]) b.T[i] = 32'sh7777_7777;
    // reference
    for (int n = 0; n < n_out; n++) begin
      int pc = 0;
      for (int r = 0; r < rows; r++) pc += popcount64(~(b.W[w_base + n * rows + r] ^ b.X[src][r]));
      if (!mode) begin
        if (n % 64 == 0) exp_x[n / 64] = '1;                      // a row starts with all ones
        exp_x[n / 64][n % 64] = (pc >= b.P[thr_base + n]);
      end else begin
        score[n] = 2 * pc + b.P[thr_base + n];
        if (n == 0 || score[n] > score[best]) best = n;
      end
    end
    b.run(operands(mode, src, dst, rows, w_base, n_out, thr_base), clocks, has_result, result);
    if (b.refused) begin bad++; $error("%s: the engine refused legal operands", what); end
    if (!mode) begin
      for (int r = 0; r < 16; r++)
        if (b.X[dst][r] !== exp_x[r]) begin bad++; if (bad <= 3) $error("%s: bit row %0d = %h, expected %h", what, r, b.X[dst][r], exp_x[r]); end
      if (has_result) begin bad++; $error("%s: a hidden layer reported a result", what); end
    end else begin
      for (int n = 0; n < n_out; n++)
        if (b.T[n] !== score[n]) begin bad++; if (bad <= 3) $error("%s: score[%0d] = %0d, expected %0d", what, n, b.T[n], score[n]); end
      if (n_out < 256 && b.T[n_out] !== 32'sh7777_7777) begin bad++; $error("%s: wrote past the last score", what); end
      if (!has_result || result !== 16'(best)) begin bad++; $error("%s: result %0d (valid %0b), expected %0d", what, result, has_result, best); end
    end
    if (fixed_clocks < 0) fixed_clocks = clocks - n_out * rows;
    if (clocks - n_out * rows != fixed_clocks) begin
      bad++; $error("%s: %0d clocks = one per row + %0d, expected + %0d", what, clocks, clocks - n_out * rows, fixed_clocks);
    end
    errors += bad;
  endtask

  initial begin
    foreach (b.P[i]) b.P[i] = '0;
    foreach (b.W[i]) b.W[i] = '0;
    check("hidden 256 x 13 rows (the MNIST layer)", 0, 0, 13, 8192, 256, 128);
    check("output 10 x 4 rows",                     1, 1, 4, 11520, 10, 384);
    check("hidden, one neuron, one row",            0, 0, 1, 0, 1, 0);
    check("hidden, 65 neurons: a partial second row", 0, 1, 2, 100, 65, 10);
    check("hidden, 64 neurons: exactly one row",    0, 0, 3, 300, 64, 0);
    check("hidden, 500 neurons, 16 rows",           0, 0, 16, 0, 500, 0);
    check("hidden, 512 neurons: every threshold",   0, 1, 16, 0, 512, 0);
    check("output, one neuron",                     1, 0, 5, 500, 1, 7);
    check("output, 256 neurons",                    1, 0, 2, 600, 256, 200);
    for (int n = 0; n < 25; n++) begin
      automatic bit mode = $urandom_range(0, 1);
      check($sformatf("random layer %0d", n), mode, $urandom_range(0, 1), $urandom_range(1, 16), $urandom_range(0, 8000),
            mode ? $urandom_range(1, 256) : $urandom_range(1, 500), $urandom_range(0, 11));
    end
    // illegal operands: refused in the clock after start, nothing written
    b.expect_refusal("no rows",                         operands(0, 0, 1, 0, 0, 10, 0), errors);
    b.expect_refusal("17 rows",                         operands(0, 0, 1, 17, 0, 10, 0), errors);
    b.expect_refusal("no neurons",                      operands(0, 0, 1, 4, 0, 0, 0), errors);
    b.expect_refusal("bit buffer 2 as source",          operands(0, 2, 1, 4, 0, 10, 0), errors);
    b.expect_refusal("bit buffer 2 as destination",     operands(0, 0, 2, 4, 0, 10, 0), errors);
    b.expect_refusal("hidden layer onto its own input", operands(0, 1, 1, 4, 0, 10, 0), errors);
    b.expect_refusal("hidden layer of 513 neurons",     operands(0, 0, 1, 4, 0, 513, 0), errors);
    b.expect_refusal("thresholds past index 511",       operands(0, 0, 1, 4, 0, 13, 500), errors);
    b.expect_refusal("output layer of 257 neurons",     operands(1, 0, 1, 4, 0, 257, 0), errors);
    b.expect_refusal("weight row 16384",                operands(0, 0, 1, 4, 16384, 10, 0), errors);
    $display("  fixed part of the run time: %0d clocks; %0d illegal operands refused", fixed_clocks, b.refusals);
    if (errors == 0) $display("TB_ENG_BNN PASS"); else $display("TB_ENG_BNN FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
