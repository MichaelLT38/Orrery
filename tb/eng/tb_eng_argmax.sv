// Unit test of argmax_unit at the engine port (tb/eng/eng_bench.sv).
// Checks the index, the tie rule (lowest index), both buffers, the timing (n values take n + 2
// clocks), and that illegal operands are refused.
`timescale 1ns/1ps
module tb_eng_argmax;
  import orrery_pkg::*;
  import eng_pkg::*;
  eng_bench #(.ENGINE(ENG_ARGMAX)) b ();
  int errors = 0;

  function automatic op_argmax_t operands(int buf_id, int len);
    op_argmax_t op = '0;
    op.src    = 8'(buf_id);
    op.length = 16'(len);
    return op;
  endfunction

  task automatic check(string what, int buf_id, int len);
    int clocks, best = 0;
    bit has_result;
    logic [15:0] result;
    for (int i = 1; i < len; i++)
      if ((buf_id == 2 ? b.B[i] : b.A[i]) > (buf_id == 2 ? b.B[best] : b.A[best])) best = i;   // strictly greater
    b.run(operands(buf_id, len), clocks, has_result, result);
    if (b.refused)            begin errors++; $error("%s: legal operands were refused", what); end
    if (!has_result)          begin errors++; $error("%s: no result reported", what); end
    if (result !== 16'(best)) begin errors++; $error("%s: index %0d, expected %0d", what, result, best); end
    if (clocks != len + 2)    begin errors++; $error("%s: %0d clocks, expected %0d", what, clocks, len + 2); end
  endtask

  initial begin
    // random values in both buffers
    for (int i = 0; i < 2048; i++) begin b.A[i] = 8'($urandom); b.B[i] = 8'($urandom); end
    foreach (b.P[i]) b.P[i] = '0;
    check("one value",           1, 1);
    check("two values",          1, 2);
    check("ten values, A",       1, 10);
    check("ten values, B",       2, 10);
    check("255 values",          1, 255);
    check("2048 values: a whole buffer", 2, 2048);
    b.B[2047] = 8'sd127; for (int i = 0; i < 2047; i++) if (b.B[i] == 8'sd127) b.B[i] = 8'sd126;
    check("the largest value in the last place of the buffer", 2, 2048);
    for (int k = 0; k < 40; k++) begin
      for (int i = 0; i < 64; i++) b.A[i] = 8'($urandom_range(0, 7)) - 8'sd4;      // few distinct values: many ties
      check($sformatf("ties, run %0d", k), 1, $urandom_range(1, 64));
    end
    for (int i = 0; i < 16; i++) b.A[i] = 8'sd5;       check("all equal: index 0", 1, 16);
    for (int i = 0; i < 16; i++) b.A[i] = -8'sd128;    check("all at the minimum", 1, 16);
    for (int i = 0; i < 16; i++) b.A[i] = -8'sd100 + 8'(i); check("largest value last", 1, 16);
    b.A[3] = 8'sd127; b.A[9] = 8'sd127;                check("two maxima: the first wins", 1, 16);

    b.expect_refusal("no values",              operands(1, 0), errors);
    b.expect_refusal("more than a buffer holds", operands(1, 2049), errors);
    b.expect_refusal("buffer 0",               operands(0, 10), errors);
    b.expect_refusal("buffer 3",               operands(3, 10), errors);

    $display("  %0d illegal operands refused", b.refusals);
    if (errors == 0) $display("TB_ENG_ARGMAX PASS"); else $display("TB_ENG_ARGMAX FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
