// Testbench of lab 2: rescale_fp against the function of the handout.
`timescale 1ns/1ps
module tb_rescale_fp;
  logic clk = 1'b0, rst_n = 1'b0;
  always #20.833 clk = ~clk;

  logic               in_v = 1'b0;
  logic signed [31:0] acc = '0;
  logic [15:0]        m0 = 16'h8000;
  logic [4:0]         shift = '0;
  logic               relu = 1'b0;
  logic               out_v;
  logic signed [7:0]  y;
  rescale_fp dut (.*);

  localparam int MAX_CLOCKS = 24;

  function automatic int expected(longint a, int unsigned m, int s, bit r);
    longint p = a * longint'(m);
    longint q = (p + (longint'(1) <<< (15 + s))) >>> (16 + s);     // arithmetic shift: the floor
    if (q > 127)  q = 127;
    if (q < -128) q = -128;
    if (r && q < 0) q = 0;
    return int'(q);
  endfunction

  int errors = 0, cases = 0, slowest = 0;
  int answers = 0, asked = 0;
  always @(negedge clk) if (rst_n && out_v === 1'b1) answers++;

  task automatic one(longint a, int unsigned m, int s, bit r);
    int waited = 0;
    int want = expected(a, m, s, r);
    @(posedge clk); #1;
    acc = 32'(a); m0 = 16'(m); shift = 5'(s); relu = r; in_v = 1'b1;
    @(posedge clk); #1;
    in_v = 1'b0; acc = 'x; m0 = 'x; shift = 'x; relu = 1'bx;       // the inputs are valid for one clock
    asked++;
    do begin @(negedge clk); waited++; end while (out_v !== 1'b1 && waited <= MAX_CLOCKS);
    cases++;
    if (out_v !== 1'b1) begin
      errors++;
      if (errors <= 5) $display("  no answer within %0d clocks (acc %0d, m0 %0d, shift %0d)", MAX_CLOCKS, a, m, s);
    end else begin
      if (waited > slowest) slowest = waited;
      if ($signed(y) !== want) begin
        errors++;
        if (errors <= 5) $display("  acc %0d, m0 %0d, shift %0d, relu %0b: y = %0d, expected %0d", a, m, s, r, $signed(y), want);
      end
    end
    @(negedge clk);
    if (out_v === 1'b1) begin errors++; if (errors <= 5) $display("  out_v is high for more than one clock"); end
  endtask

  initial begin
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // corner cases: zero, the two ends of m0 and of shift, ties, saturation in both directions
    one(0, 32768, 0, 0);
    one(1, 32768, 0, 0);                    // 0.5 rounds up to 1
    one(-1, 32768, 0, 0);                   // -0.5 rounds up to 0
    one(3, 32768, 0, 0);                    // 1.5 -> 2
    one(-3, 32768, 0, 0);                   // -1.5 -> -1
    one(127, 65535, 0, 0);
    one(-128, 65535, 0, 0);
    one(254, 32768, 0, 0);                  // exactly 127
    one(255, 32768, 0, 0);                  // 127.5 -> 128 -> saturates
    one(-257, 32768, 0, 0);
    one(64'sd2147483647, 65535, 0, 0);
    one(-64'sd2147483648, 65535, 0, 0);
    one(64'sd2147483647, 65535, 15, 1);
    one(-64'sd2147483648, 65535, 15, 1);
    one(-1000, 40000, 3, 1);                // negative with ReLU
    one(4194304, 32768, 15, 0);             // 2^22 * 0.5 / 2^15 = 64

    // random cases: sums of the size that a layer produces, and a few of any size
    for (int k = 0; k < 3000; k++) begin
      automatic longint a;
      automatic int unsigned m = 32768 + $urandom_range(0, 32767);
      automatic int s = $urandom_range(0, 15);
      if (k % 10 == 0) a = longint'($signed($urandom()));
      else             a = longint'($signed($urandom())) >>> $urandom_range(8, 20);
      one(a, m, s, bit'($urandom_range(0, 1)));
    end

    repeat (30) @(posedge clk);
    if (answers != asked) begin errors++; $display("  %0d answers for %0d inputs", answers, asked); end
    if (errors == 0) $display("LAB PASS %0d cases, the slowest answer after %0d clocks", cases, slowest);
    else             $display("LAB FAIL %0d errors in %0d cases", errors, cases);
    $finish;
  end

  initial begin
    #2s;
    $display("LAB FAIL the testbench did not finish");
    $finish;
  end
endmodule
