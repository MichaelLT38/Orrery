// mac_pair (one MAC16 in dual 8x8 mode, two accumulators built from logic cells) against plain
// arithmetic, using Radiant's simulation model of the MAC16.
//
// The model below states the timing an engine relies on:
//   a product is added two clocks after its operands are presented;
//   a load clears both accumulators one clock after it is requested, in place of that clock's addition.
// The test covers the corner products, a product lost to a load, a product presented together
// with a load, sums that wrap at ACC_W bits, and random traffic. Two widths are tested, because
// the width is a build parameter.
`timescale 1ns/1ps
module tb_mac_pair;
  logic clk = 0, load = 0, en = 0;
  logic signed [7:0] a_lo = 0, a_hi = 0, b = 0;
  always #5 clk = ~clk;

  int errors = 0;

  // one device and its reference model per width
  for (genvar w = 0; w < 2; w++) begin : g_w
    localparam int ACC_W = w ? 24 : 32;
    logic signed [ACC_W-1:0] acc_lo, acc_hi, m_lo = 'x, m_hi = 'x;
    logic                    v1 = 0;
    logic signed [ACC_W-1:0] p_lo = 0, p_hi = 0;
    int                      checks = 0, lost = 0;
    bit                      loaded = 0;

    mac_pair #(.ACC_W(ACC_W)) dut (.clk, .load, .en, .a_lo, .a_hi, .b, .acc_lo, .acc_hi);

    always @(posedge clk) begin
      v1 <= en;  p_lo <= ACC_W'(a_lo) * ACC_W'(b);  p_hi <= ACC_W'(a_hi) * ACC_W'(b);
      if (load)    begin m_lo <= '0; m_hi <= '0; end
      else if (v1) begin m_lo <= m_lo + p_lo; m_hi <= m_hi + p_hi; end
    end
    always @(negedge clk) begin
      if (load) loaded = 1;
      if (load && v1) lost++;
      if (loaded && !$isunknown(m_lo)) begin
        checks++;
        if (acc_lo !== m_lo || acc_hi !== m_hi) begin
          errors++;
          if (errors < 10) $error("ACC_W %0d, t=%0t: lo %0d (expected %0d), hi %0d (expected %0d)", ACC_W, $time, acc_lo, m_lo, acc_hi, m_hi);
        end
      end
    end
  end

  task automatic step(input bit e, input bit l, input logic signed [7:0] x0, x1, w);
    en <= e; load <= l; a_lo <= x0; a_hi <= x1; b <= w;
    @(posedge clk);
  endtask
  task automatic idle(int n = 3);
    repeat (n) step(0, 0, 0, 0, 0);
  endtask
  task automatic expect_acc(string what, longint lo, longint hi);
    @(negedge clk);
    if (g_w[0].acc_lo !== 32'(lo) || g_w[0].acc_hi !== 32'(hi)) begin
      errors++; $error("%s: lo %0d, hi %0d, expected %0d and %0d", what, g_w[0].acc_lo, g_w[0].acc_hi, lo, hi);
    end
  endtask

  initial begin
    step(0, 1, 0, 0, 0); idle();
    expect_acc("after the first load", 0, 0);
    // corner products: the two halves are independent
    step(1, 0, -128, -128, -128); step(1, 0, 127, -128, -128); step(1, 0, -128, 127, 127); step(1, 0, -1, 1, -1); idle();
    expect_acc("corner products", 16384 - 16256 - 16256 + 1, 16384 + 16384 + 16129 - 1);
    // operands presented together with a load belong to the new sum
    step(1, 1, 5, 7, 3); step(1, 0, 2, 2, 2); idle();
    expect_acc("operands presented with the load", 15 + 4, 21 + 4);
    // operands presented one clock before a load are lost
    step(1, 0, 100, 100, 100); step(0, 1, 0, 0, 0); idle();
    expect_acc("operands presented before the load", 0, 0);
    // a long sum of one sign: 784 products of -128 x 127 need 25 bits. The 32-bit pair holds it,
    // and the 24-bit pair holds it modulo 2^24 (the reference model wraps in the same way).
    step(0, 1, 0, 0, 0);
    repeat (784) step(1, 0, -128, 127, 127);
    idle();
    expect_acc("784 products", -784 * 16256, 784 * 16129);
    // random traffic: about one load in 200 clocks, enables three clocks in four
    repeat (40000) step($urandom_range(0, 3) != 0, $urandom_range(0, 199) == 0,
                        $signed(8'($urandom)), $signed(8'($urandom)), $signed(8'($urandom)));
    idle();
    $display("tb_mac_pair: %0d checks per width, %0d loads with a product lost", g_w[0].checks, g_w[0].lost);
    if (errors == 0 && g_w[0].lost > 0) $display("TB_MAC_PAIR PASS"); else $display("TB_MAC_PAIR FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
