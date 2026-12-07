// Testbench of lab 3: nz_scan against the timing of the handout.
//
// The checker keeps the positions that the module still owes. In every clock in which it owes
// one, the module must report the lowest of them, and in every other clock valid must be low.
`timescale 1ns/1ps
module tb_nz_scan;
  logic clk = 1'b0, rst_n = 1'b0;
  always #20.833 clk = ~clk;

  logic        load = 1'b0;
  logic [63:0] row = '0;
  logic        valid, last;
  logic [5:0]  index;
  nz_scan dut (.*);

  int owed [$];                 // positions still to be reported, lowest first
  int errors = 0, rows = 0, reported = 0, clocks = 0, load_errors = 0;

  // the module takes the row at the clock edge
  always @(posedge clk) if (rst_n && load) begin
    if (owed.size() != 0) load_errors++;          // a fault of this testbench, not of the module
    for (int i = 0; i < 64; i++) if (row[i]) owed.push_back(i);
    rows++;
  end

  // the middle of every clock
  always @(negedge clk) if (rst_n) begin
    clocks++;
    if (owed.size() != 0) begin
      automatic int want = owed.pop_front();
      automatic bit want_last = (owed.size() == 0);
      reported++;
      if (valid !== 1'b1) begin
        errors++; if (errors <= 8) $display("  clock %0d: valid is low, and position %0d is due", clocks, want);
      end else if (index !== 6'(want)) begin
        errors++; if (errors <= 8) $display("  clock %0d: position %0d, expected %0d", clocks, index, want);
      end else if (last !== want_last) begin
        errors++; if (errors <= 8) $display("  clock %0d: last = %0b with position %0d, expected %0b", clocks, last, want, want_last);
      end
    end else if (valid !== 1'b0) begin
      errors++; if (errors <= 8) $display("  clock %0d: valid is high, and no position is due", clocks);
    end
  end

  // Gives the module one row. The row is offered just after a clock edge, in a clock in which
  // the module owes one position at most, which is the clock of `last` or an idle clock.
  task automatic give(logic [63:0] r, int idle);
    while (owed.size() > 1) begin @(posedge clk); #1; end
    repeat (idle) begin @(posedge clk); #1; end
    load = 1'b1; row = r;
    @(posedge clk); #1;
    load = 1'b0; row = 'x;
  endtask

  function automatic logic [63:0] rnd64();
    return {$urandom(), $urandom()};
  endfunction

  initial begin
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk); #1;

    give(64'h0000_0000_0000_0001, 0);
    give(64'h8000_0000_0000_0000, 2);
    give(64'h0000_0000_0000_0000, 0);             // no ones: no clock with valid
    give(64'h0000_0000_0000_0000, 0);
    give(64'h8000_0000_0000_0001, 0);
    give(64'hFFFF_FFFF_FFFF_FFFF, 0);
    give(64'hFFFF_FFFF_FFFF_FFFF, 0);             // the next row follows without an idle clock
    give(64'h0000_0001_0000_0000, 1);
    give(64'hAAAA_AAAA_AAAA_AAAA, 0);
    give(64'h5555_5555_5555_5555, 0);

    for (int k = 0; k < 2000; k++) begin
      logic [63:0] r;
      case (k % 5)
        0: r = rnd64();                                   // half of the positions
        1: r = rnd64() & rnd64() & rnd64();               // one in eight, the density of an image
        2: r = rnd64() | rnd64();                         // three in four
        3: r = 64'd1 << $urandom_range(0, 63);            // a single one
        4: r = rnd64() & rnd64() & rnd64() & rnd64() & rnd64() & rnd64();   // often no one at all
      endcase
      give(r, ($urandom_range(0, 3) == 0) ? $urandom_range(1, 3) : 0);
    end
    while (owed.size() != 0) @(posedge clk);
    repeat (4) @(posedge clk);

    if (load_errors != 0)  $display("LAB FAIL the testbench offered a row too early (%0d times): report this", load_errors);
    else if (errors == 0)  $display("LAB PASS %0d rows, %0d positions", rows, reported);
    else                   $display("LAB FAIL %0d errors in %0d rows", errors, rows);
    $finish;
  end

  initial begin
    #1s;
    $display("LAB FAIL the testbench did not finish");
    $finish;
  end
endmodule
