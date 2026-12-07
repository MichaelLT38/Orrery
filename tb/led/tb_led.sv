// led_activity: the pulse stretcher for the status light, with short hold times for simulation.
// The module counts ticks; here a tick comes every TICK clocks. A hold of N ticks lasts between
// (N-1)*TICK and N*TICK clocks, depending on where busy ends between two ticks.
//  1. a short busy pulse shows "working" for THINK ticks after busy, then "ready" for DONE ticks
//  2. inferences that follow each other with gaps shorter than the hold keep it "working"
//  3. a new inference during "ready" goes straight back to "working"
//  4. busy without a result never shows "ready"
`timescale 1ns/1ps
module tb_led;
  localparam int TICK = 4, THINK = 10, DONE = 8;   // THINK > DONE, as in hardware
  logic clk = 1'b0, rst_n = 1'b0, busy = 1'b0, done = 1'b0, tick = 1'b0;
  logic [1:0] state;
  int errors = 0;
  always #5 clk = ~clk;

  // free-running tick, one clock in every TICK
  int unsigned phase = 0;
  always @(posedge clk) begin
    phase <= (phase + 1) % TICK;
    tick  <= (phase == TICK - 2);
  end

  led_activity #(.THINK_TICKS(THINK), .DONE_TICKS(DONE)) dut (.*);

  // an inference: busy for n clocks, then done for one clock as busy drops (as the engines do)
  task automatic infer(int n, bit with_done = 1);
    busy = 1'b1; repeat (n) @(posedge clk); #1;
    busy = 1'b0; done = with_done; @(posedge clk); #1; done = 1'b0;
  endtask
  // count consecutive clocks in state s (stop at the first other state)
  task automatic run_length(input logic [1:0] s, output int n);
    n = 0; while (state === s && n < 1000) begin @(posedge clk); #1; n++; end
  endtask
  task automatic check(string what, bit ok);
    if (!ok) begin errors++; $error("%s", what); end else $display("  ok  %s", what);
  endtask
  function automatic bit held(int n, int ticks);   // n clocks is a hold of `ticks` ticks
    return n > (ticks - 1) * TICK - 2 && n <= ticks * TICK + 1;
  endfunction

  initial begin
    int n;
    repeat (3) @(posedge clk); rst_n = 1'b1; @(posedge clk); #1;
    check("idle after reset", state == 2'd0);

    // 1. one short inference, started at each phase of the tick
    for (int p = 0; p < TICK; p++) begin
      repeat (p) @(posedge clk); #1;
      infer(5);
      run_length(2'd1, n); check($sformatf("working held %0d clocks after busy (%0d ticks of %0d)", n, THINK, TICK), held(n, THINK));
      run_length(2'd2, n); check($sformatf("ready shown %0d clocks (%0d ticks)", n, DONE), held(n, DONE));
      check("idle again", state == 2'd0);
    end

    // 2. six inferences with 10-clock gaps never leave "working"
    infer(3);
    for (int k = 0; k < 5; k++) begin
      repeat (10) begin @(posedge clk); #1; check_th: assert (state == 2'd1) else begin errors++; $error("left working between inferences"); end end
      infer(3);
    end
    run_length(2'd1, n); run_length(2'd2, n); check("one ready flash after the batch", held(n, DONE));

    // 3. interrupt "ready"
    infer(4); run_length(2'd1, n);
    check("ready after working", state == 2'd2);
    repeat (5) @(posedge clk); #1;
    busy = 1'b1; @(posedge clk); #1;
    check("a new inference interrupts ready", state == 2'd1);
    busy = 1'b0; done = 1'b1; @(posedge clk); #1; done = 1'b0;
    run_length(2'd1, n); run_length(2'd2, n); check("and gets its own ready flash", held(n, DONE));

    // 4. busy without a result
    infer(4, 0); run_length(2'd1, n); check("no ready without a result", state == 2'd0);

    if (errors == 0) $display("TB_LED PASS"); else $display("TB_LED FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
