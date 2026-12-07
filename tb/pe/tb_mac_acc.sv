// mac_acc (one MAC16 with its own 32-bit accumulator) against plain arithmetic, using Radiant's
// simulation model of the MAC16.
//
// The model below states the timing an engine relies on:
//   a product is added three clocks after its operands are presented;
//   a load takes effect two clocks after it is requested, with the start value sampled one clock
//   after the request, and it replaces the addition of that clock.
// The test covers the corner products, a product lost to a load, a product presented together
// with a load, loads on consecutive clocks, sums that need all 32 bits, and random traffic.
`timescale 1ns/1ps
module tb_mac_acc;
  logic clk = 0, load = 0, en = 0;
  logic signed [7:0]  a = 0, b = 0;
  logic signed [31:0] start = 0, acc;
  always #5 clk = ~clk;

  mac_acc dut (.clk, .load, .start, .en, .a, .b, .acc);

  // reference model
  logic signed [31:0] m_acc = 'x;
  logic               v1 = 0, v2 = 0, ld = 0;
  logic signed [31:0] p1 = 0, p2 = 0;
  always @(posedge clk) begin
    v1 <= en;  p1 <= 32'(a) * 32'(b);
    v2 <= v1;  p2 <= p1;
    ld <= load;
    if (ld)      m_acc <= start;             // start is sampled in the clock after the request
    else if (v2) m_acc <= m_acc + p2;
  end

  int errors = 0, checks = 0, lost = 0, loads = 0;
  logic signed [31:0] lo = 32'sh7FFF_FFFF, hi = 32'sh8000_0000;
  bit loaded = 0;
  always @(negedge clk) begin
    if (ld) loaded = 1;
    if (ld && v2) lost++;
    if (ld) loads++;
  end
  always @(negedge clk) if (loaded && !$isunknown(m_acc)) begin
    checks++;
    if (acc !== m_acc) begin
      errors++;
      if (errors < 10) $error("t=%0t acc %0d, expected %0d", $time, acc, m_acc);
    end
    if (m_acc < lo) lo = m_acc;
    if (m_acc > hi) hi = m_acc;
  end

  // one clock of stimulus; `s` is the start value for a load requested in the previous clock
  task automatic step(input bit e, input bit l, input logic signed [7:0] x, w, input logic signed [31:0] s = 0);
    en <= e; load <= l; a <= x; b <= w; start <= s;
    @(posedge clk);
  endtask
  task automatic idle(int n = 3);
    repeat (n) step(0, 0, 0, 0);
  endtask
  task automatic expect_acc(string what, logic signed [31:0] want);
    @(negedge clk);
    if (acc !== want) begin errors++; $error("%s: acc %0d, expected %0d", what, acc, want); end
  endtask

  initial begin
    // first load
    step(0, 1, 0, 0); step(0, 0, 0, 0, 1000); idle();
    expect_acc("after the first load", 1000);
    // corner products
    step(1, 0, -128, -128); step(1, 0, -128, 127); step(1, 0, 127, -128); step(1, 0, 127, 127); step(1, 0, -1, 1); idle(4);
    expect_acc("corner products", 1000 + 16384 - 16256 - 16256 + 16129 - 1);
    // operands presented together with a load belong to the new sum
    step(1, 1, 5, 7); step(1, 0, 2, 3, -50); idle(4);
    expect_acc("operands presented with the load", -50 + 35 + 6);
    // operands presented one clock before a load are lost
    step(1, 0, 100, 100); step(0, 1, 0, 0); step(0, 0, 0, 0, 7); idle(4);
    expect_acc("operands presented before the load", 7);
    // operands presented two clocks before a load are in the old sum, which stays visible for one more clock
    step(0, 1, 0, 0); step(0, 0, 0, 0, 0); idle();
    step(1, 0, 9, 9); step(0, 0, 0, 0); step(0, 1, 0, 0);
    @(negedge clk); #1;                        // the clock after the request: the old sum is complete
    if (acc !== 81) begin errors++; $error("old sum in the clock after a load request: %0d, expected 81", acc); end
    step(0, 0, 0, 0, 3); idle();
    expect_acc("new sum", 3);
    // loads on consecutive clocks: the last one stays
    step(0, 1, 0, 0); step(0, 1, 0, 0, 11); step(0, 0, 0, 0, 22); idle();
    expect_acc("consecutive loads", 22);
    // the full width: start near the limits and add towards them
    step(0, 1, 0, 0); step(0, 0, 0, 0, 32'sh7FFF_0000); repeat (4) step(1, 0, 127, 127); idle(4);
    expect_acc("near the upper limit", 32'sh7FFF_0000 + 4 * 16129);
    step(0, 1, 0, 0); step(0, 0, 0, 0, 32'sh8000_FFFF); repeat (4) step(1, 0, 127, -128); idle(4);
    expect_acc("near the lower limit", 32'sh8000_FFFF - 4 * 16256);
    // a long sum of one sign: 784 products of -128 x 127
    step(0, 1, 0, 0); step(0, 0, 0, 0, 0); repeat (784) step(1, 0, -128, 127); idle(4);
    expect_acc("784 products", -784 * 16256);
    // random traffic: about one load in 60 clocks, enables three clocks in four
    begin
      automatic bit prev_load = 0;
      repeat (40000) begin
        automatic bit l = ($urandom_range(0, 59) == 0);
        step($urandom_range(0, 3) != 0, l, $signed(8'($urandom)), $signed(8'($urandom)),
             prev_load ? $signed($urandom) >>> $urandom_range(0, 20) : 32'sd0);
        prev_load = l;
      end
    end
    idle(4);
    $display("tb_mac_acc: %0d checks, %0d loads (%0d with a product lost), sums from %0d to %0d", checks, loads, lost, lo, hi);
    if (errors == 0 && lost > 0) $display("TB_MAC_ACC PASS"); else $display("TB_MAC_ACC FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
