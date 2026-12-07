// Testbench of lab 10: add_unit at the engine port.
//
// The bench is the platform as an engine sees it: the two activation buffers, the operand bytes
// and start. The assertions of the engine port (tb/common/eng_checks.sv) are bound to the
// engine. The instructions come from the file named by +CASES=<file>, which the check writes
// with the assembler from add_spec.lua: one line per instruction with the operand bytes and,
// for this testbench, what they mean.
//
// The buffers behave as the memories of the chip do: a value comes back one clock after its
// address, and each buffer has one address per clock. In a clock in which a buffer is written,
// a read of that buffer returns X.
`timescale 1ns/1ps
module tb_add;
  import orrery_pkg::*;
  import eng_pkg::*;

  logic clk = 1'b0, rst_n = 1'b0;
  always #20.833 clk = ~clk;
  initial begin repeat (4) @(negedge clk); rst_n = 1'b1; end

  // ---------------- the platform's side of the port ----------------
  logic signed [7:0] A [2048], B [2048];        // the buffers
  logic signed [7:0] A0 [2048], B0 [2048];      // what they held when the instruction started
  logic                    start = 1'b0;
  logic [OPERAND_BITS-1:0] prm = '0;
  eng_req_t req;
  eng_rsp_t rsp, drives;

  logic signed [7:0] a_q, b_q;
  logic [1:0]        a_id_q;
  wire wr_a = rsp.d_we && rsp.d_id == 2'd1;
  wire wr_b = rsp.d_we && rsp.d_id == 2'd2;
  always @(posedge clk) begin
    if (wr_a) A[rsp.d_addr] <= rsp.d_wdata;
    if (wr_b) B[rsp.d_addr] <= rsp.d_wdata;
    a_q    <= wr_a ? 8'hxx : A[rsp.a_addr];
    b_q    <= wr_b ? 8'hxx : B[rsp.a_addr];
    a_id_q <= rsp.a_id;
  end
  always_comb begin
    req          = '0;
    req.prm      = prm;
    req.a_rdata  = (a_id_q == 2'd1) ? a_q : (a_id_q == 2'd2) ? b_q : 8'hxx;
    req.a2_rdata = b_q;
  end

  add_unit dut (.clk, .rst_n, .start, .req, .rsp, .drives);
  bind add_unit eng_port_checker u_port_chk (.clk, .rst_n, .start, .req, .rsp, .drives);

  // ---------------- one instruction ----------------
  int failed = 0, done_count = 0;

  // Starts the engine and waits for done. `clocks` counts from the clock of start to the clock of
  // done, both included. The operand bytes are valid one clock before start (eng_pkg, rule 1).
  task automatic run(logic [OPERAND_BITS-1:0] operands, int limit, output int clocks, output bit has_result, output bit refused);
    bit seen = 1'b0;
    wait (rst_n);
    @(posedge clk); #1; prm = operands;
    @(posedge clk); #1; start = 1'b1; clocks = 0; has_result = 1'b0; refused = 1'b0;
    while (!seen) begin
      @(negedge clk); clocks++;
      if (rsp.done) begin seen = 1'b1; has_result = rsp.result_v; refused = rsp.error; end
      if (clocks > limit + 100) seen = 1'b1;
      @(posedge clk); #1; start = 1'b0;
    end
    @(negedge clk);
  endtask

  function automatic int expected(int a, int b, bit relu);
    int s = a + b;
    if (s > 127) s = 127; else if (s < -128) s = -128;
    if (relu && s < 0) s = 0;
    return s;
  endfunction

  task automatic fail(int line, string why);
    failed++;
    if (failed <= 12) $display("  instruction %0d: %s", line, why);
  endtask

  task automatic one(int line, logic [OPERAND_BITS-1:0] operands, int dst, bit relu, int length, bit legal);
    int clocks, wrong = 0, touched = 0, first_wrong = -1, first_touched = -1;
    bit has_result, refused;
    int limit = legal ? 2 * length + 8 : 2;
    // new values in both buffers: any byte, small values, or values near the ends of the range
    for (int i = 0; i < 2048; i++) begin
      case (line % 3)
        0: begin A[i] = 8'($urandom); B[i] = 8'($urandom); end
        1: begin A[i] = 8'($urandom_range(0, 20) - 10); B[i] = 8'($urandom_range(0, 20) - 10); end
        2: begin A[i] = $urandom_range(0, 1) ? 8'sd127 - 8'($urandom_range(0, 3)) : -8'sd128 + 8'($urandom_range(0, 3));
                 B[i] = $urandom_range(0, 1) ? 8'sd127 - 8'($urandom_range(0, 3)) : -8'sd128 + 8'($urandom_range(0, 3)); end
      endcase
      A0[i] = A[i]; B0[i] = B[i];
    end
    run(operands, limit, clocks, has_result, refused);
    done_count++;
    if (clocks > limit + 100) begin fail(line, $sformatf("no done within %0d clocks (dst %0d, length %0d)", limit + 100, dst, length)); return; end

    if (!legal) begin
      if (!refused || clocks != 2) fail(line, $sformatf("dst %0d, length %0d is not refused (done after %0d clocks, error = %0b)", dst, length, clocks, refused));
      for (int i = 0; i < 2048; i++) if (A[i] !== A0[i] || B[i] !== B0[i]) touched++;
      if (touched != 0) fail(line, $sformatf("refused, and %0d values were written", touched));
      return;
    end

    if (refused)    begin fail(line, $sformatf("dst %0d, length %0d is refused", dst, length)); return; end
    if (has_result) fail(line, "done with a result, and ADD has none");
    for (int i = 0; i < 2048; i++) begin
      logic signed [7:0] d = (dst == 2) ? B[i] : A[i];
      logic signed [7:0] o = (dst == 2) ? A[i] : B[i];
      logic signed [7:0] o0 = (dst == 2) ? A0[i] : B0[i];
      logic signed [7:0] d0 = (dst == 2) ? B0[i] : A0[i];
      if (i < length) begin
        if (d !== 8'(expected(int'(A0[i]), int'(B0[i]), relu))) begin wrong++; if (first_wrong < 0) first_wrong = i; end
      end else if (d !== d0) begin touched++; if (first_touched < 0) first_touched = i; end
      if (o !== o0) begin touched++; if (first_touched < 0) first_touched = i; end
    end
    if (wrong != 0) begin
      automatic int i = first_wrong;
      automatic logic signed [7:0] d = (dst == 2) ? B[i] : A[i];
      fail(line, $sformatf("dst %0d, relu %0b, length %0d: %0d wrong values, the first at index %0d: %0d + %0d gave %0d, expected %0d",
                           dst, relu, length, wrong, i, A0[i], B0[i], d, expected(int'(A0[i]), int'(B0[i]), relu)));
    end else if (touched != 0) begin
      fail(line, $sformatf("dst %0d, length %0d: %0d values were changed that the instruction does not own, the first at index %0d", dst, length, touched, first_touched));
    end else if (clocks > limit) begin
      fail(line, $sformatf("%0d clocks for %0d values, and the limit is %0d", clocks, length, limit));
    end
  endtask

  initial begin
    string file;
    int fd, line = 0, n, dst, relu, length, legal;
    logic [OPERAND_BITS-1:0] operands;
    if (!$value$plusargs("CASES=%s", file)) begin $display("LAB FAIL no +CASES=<file>"); $finish; end
    fd = $fopen(file, "r");
    if (fd == 0) begin $display("LAB FAIL cannot read %s", file); $finish; end
    forever begin
      n = $fscanf(fd, "%h %d %d %d %d", operands, dst, relu, length, legal);
      if (n != 5) break;
      line++;
      one(line, operands, dst, relu != 0, length, legal != 0);
    end
    $fclose(fd);
    if (line == 0)        $display("LAB FAIL the file of instructions is empty");
    else if (failed == 0) $display("LAB PASS %0d instructions", line);
    else                  $display("LAB FAIL %0d of %0d instructions", failed, line);
    $finish;
  end
endmodule
