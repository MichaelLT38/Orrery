// Testbench of lab 9: top2_unit at the engine port, against the specification in the handout.
//
// The bench is the platform as an engine sees it: two activation buffers that return a value one
// clock after its address, the operand bytes, and start. The assertions of the engine port
// (tb/common/eng_checks.sv) are bound to the engine.
//
//   +SHOW=<n>    prints the buffer and every clock of run n
`timescale 1ns/1ps
module tb_top2;
  import orrery_pkg::*;
  import eng_pkg::*;

  logic clk = 1'b0, rst_n = 1'b0;
  always #20.833 clk = ~clk;
  initial begin repeat (4) @(negedge clk); rst_n = 1'b1; end

  // ---------------- the platform's side of the port ----------------
  logic signed [7:0] A [256];          // activation buffer A (id 1)
  logic signed [7:0] B [256];          // activation buffer B (id 2)
  logic                    start = 1'b0;
  logic [OPERAND_BITS-1:0] prm = '0;
  eng_req_t req;
  eng_rsp_t rsp, drives;

  logic signed [7:0] a_q, b_q;
  logic [1:0]        a_id_q;
  always @(posedge clk) begin
    a_q    <= A[rsp.a_addr[7:0]];
    b_q    <= B[rsp.a_addr[7:0]];
    a_id_q <= rsp.a_id;
  end
  always_comb begin
    req          = '0;
    req.prm      = prm;
    req.a_rdata  = (a_id_q == 2'd2) ? b_q : a_q;
    req.a2_rdata = b_q;
  end

  top2_unit dut (.clk, .rst_n, .start, .req, .rsp, .drives);
  bind top2_unit eng_port_checker u_port_chk (.clk, .rst_n, .start, .req, .rsp, .drives);

  // ---------------- one run ----------------
  int show = -1;
  initial void'($value$plusargs("SHOW=%d", show));

  int run_no = 0, failed = 0, checks = 0;

  function automatic op_argmax_t operands(int buf_id, int len);
    op_argmax_t op = '0;
    op.src    = 8'(buf_id);
    op.length = 16'(len);
    return op;
  endfunction

  function automatic int value(int buf_id, int i);
    return (buf_id == 2) ? int'(B[i]) : int'(A[i]);
  endfunction

  // Starts the engine and waits for done. `clocks` counts from the clock of start to the clock of
  // done, both included. The operand bytes are valid one clock before start (eng_pkg, rule 1).
  task automatic run(int buf_id, int len, output int clocks, output bit has_result, output logic [15:0] result, output bit refused);
    bit seen = 1'b0;
    bit shown;
    wait (rst_n);
    run_no++;
    shown = (show == run_no);
    if (shown) begin
      $write("  run %0d: buffer %0d, length %0d, values", run_no, buf_id, len);
      for (int i = 0; i < len && i < 256; i++) $write(" %0d", value(buf_id, i));
      $write("\n");
    end
    @(posedge clk); #1; prm = operands(buf_id, len);
    @(posedge clk); #1; start = 1'b1; clocks = 0; has_result = 1'b0; result = '0; refused = 1'b0;
    while (!seen) begin
      @(negedge clk); clocks++;                      // the middle of the clock: everything has settled
      if (shown) $display("    clock %0d: a_addr %0d, a_rdata %0d, busy %b, done %b, error %b, result %04h",
                          clocks, rsp.a_addr, $signed(req.a_rdata), rsp.busy, rsp.done, rsp.error, rsp.result);
      if (rsp.done) begin seen = 1'b1; has_result = rsp.result_v; result = rsp.result; refused = rsp.error; end
      if (clocks > 2000) begin seen = 1'b1; end
      @(posedge clk); #1; start = 1'b0;
    end
    @(negedge clk);
  endtask

  task automatic fail(string what, string why);
    failed++;
    if (failed <= 12) $display("  run %0d, %s: %s", run_no, what, why);
  endtask

  // A legal run: the result and the number of clocks
  task automatic check(string what, int buf_id, int len);
    int clocks, best = 0, second = -128;
    bit has_result, refused;
    logic [15:0] result, want;
    for (int i = 1; i < len; i++) if (value(buf_id, i) > value(buf_id, best)) best = i;        // the lowest index wins
    for (int i = 0; i < len; i++) if (i != best && value(buf_id, i) > second) second = value(buf_id, i);
    want = {8'(value(buf_id, best) - second), 8'(best)};
    run(buf_id, len, clocks, has_result, result, refused);
    checks++;
    if (clocks > 2000)          fail(what, "the engine did not report done");
    else if (refused)           fail(what, "legal operands were refused");
    else if (!has_result)       fail(what, "done without a result");
    else if (result !== want)   fail(what, $sformatf("index %0d and margin %0d, expected index %0d and margin %0d", result[7:0], result[15:8], want[7:0], want[15:8]));
    else if (clocks != len + 2) fail(what, $sformatf("%0d clocks for %0d values, expected %0d", clocks, len, len + 2));
  endtask

  // Illegal operands: done with error in the clock after start, and no result
  task automatic check_refusal(string what, int buf_id, int len);
    int clocks; bit has_result, refused; logic [15:0] result;
    run(buf_id, len, clocks, has_result, result, refused);
    checks++;
    if (!refused || clocks != 2) fail(what, $sformatf("not refused (done after %0d clocks, error = %0b)", clocks, refused));
    else if (has_result)         fail(what, "refused, but with a result");
  endtask

  task automatic fill(int lo, int hi);
    for (int i = 0; i < 256; i++) begin A[i] = 8'($urandom_range(0, hi - lo) + lo); B[i] = 8'($urandom_range(0, hi - lo) + lo); end
  endtask

  initial begin
    fill(-128, 127);

    A[0] = 5;  A[1] = 3;                                check("two values, the larger first", 1, 2);
    A[0] = 3;  A[1] = 5;                                check("two values, the larger second", 1, 2);
    A[0] = -128; A[1] = 127;                            check("the two ends of the range", 1, 2);
    A[0] = 127;  A[1] = -128;                           check("the two ends of the range, reversed", 1, 2);
    for (int i = 0; i < 8; i++) A[i] = 8'(10 * i - 40); check("eight rising values", 1, 8);
    for (int i = 0; i < 8; i++) A[i] = 8'(40 - 10 * i); check("eight falling values", 1, 8);
    A[0] = 1; A[1] = 7; A[2] = 7; A[3] = 2;             check("two equal maxima", 1, 4);
    for (int i = 0; i < 6; i++) A[i] = 8'sd9;           check("six equal values", 1, 6);
    for (int i = 0; i < 6; i++) A[i] = -8'sd128;        check("six values at the minimum", 1, 6);
    A[0] = 4; A[1] = 90; A[2] = 60; A[3] = 100;         check("the runner-up before the largest", 1, 4);

    // one run after another, the second with smaller values in the other buffer
    for (int i = 0; i < 16; i++) begin A[i] = 8'(100 + i); B[i] = 8'(i - 60); end
    check("sixteen large values in A", 1, 16);
    check("then sixteen small values in B", 2, 16);

    // a whole buffer
    fill(-128, 126); B[255] = 8'sd127;                  check("256 values, the largest in the last place", 2, 256);
    fill(-128, 127);                                    check("256 random values", 1, 256);

    // random runs: every length, wide and narrow ranges of values
    for (int k = 0; k < 300; k++) begin
      case (k % 3)
        0: fill(-128, 127);
        1: fill(-3, 3);              // many ties
        2: fill(100, 127);
      endcase
      check("a random run", 1 + (k % 2), $urandom_range(2, (k % 5 == 0) ? 256 : 24));
    end

    check_refusal("length 0", 1, 0);
    check_refusal("length 1", 1, 1);
    check_refusal("length 257", 1, 257);
    check_refusal("buffer 0", 0, 10);
    check_refusal("buffer 3", 3, 10);
    fill(-128, 127);                                    check("a legal run after the refusals", 2, 40);

    if (failed == 0) $display("LAB PASS %0d runs", checks);
    else             $display("LAB FAIL %0d of %0d runs", failed, checks);
    $finish;
  end
endmodule
