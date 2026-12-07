// A check that is bound into a routed netlist for the post-route simulation.
//
// ebr_watch is attached to every block RAM of the netlist. At each rising clock edge it looks at
// the values the RAM is about to sample: a read and a write of the same row in one clock is an
// error, because the device defines no read data for it (rtl/mem/ram_dp.sv, rule 1). A row is
// the low 8 address bits: the RAM is 256 rows of 16 bits in every shape.
//
// The library model prints its own warning for this case ("Write-Read collision detected"), but
// it prints that whenever both enables are high at one row, also between two clock edges while
// signals are still on their way. This check samples at the edge, names the RAM, and decides.
//
// Where it is attached. The library cell itself (EBR_B) is compiled without debug access and
// takes no bind. backanno wraps that cell in modules of the netlist named EBR_B<suffix>, one per
// configuration, with one pin per address bit. tools/sim_post.lua reads those module names
// from the netlist and writes a bind statement for each (build/post_<design>/post_binds.sv).
//
// Each instance prints one line when the simulation starts. tools/post_check.lua counts those
// lines against the block RAMs in the netlist, so a watcher that failed to attach is noticed.
//
// For debugging, +EBR_TRACE=<text> prints every write and every read of the block RAMs whose
// path contains <text> (for example +EBR_TRACE=u_txq for the reply FIFO): the address, the 16
// data pins of a write, and the 16 data pins one clock after a read.
`timescale 1ns/1ps
module ebr_watch (
  input logic        RCLK, RCLKE, RE,
  input logic        WCLKE, WE,
  input logic [10:0] RADDR, WADDR,
  input logic [15:0] WDATA, RDATA
);
  initial $display("EBR_WATCH %m");

  // optional trace
  string  want, path;
  bit     trace = 1'b0;
  logic   rd_q = 1'b0;
  logic [10:0] ra_q;
  initial begin
    path = $sformatf("%m");
    if ($value$plusargs("EBR_TRACE=%s", want)) begin
      for (int i = 0; i + want.len() <= path.len(); i++) if (path.substr(i, i + want.len() - 1) == want) trace = 1'b1;
    end
  end
  always @(posedge RCLK) begin
    if (trace) begin
      if (WE === 1'b1 && WCLKE === 1'b1) $display("EBR_TRACE %0t %m write %0d <- %04h %b", $time, WADDR, WDATA, WDATA[7:0]);
      if (rd_q)                          $display("EBR_TRACE %0t %m read  %0d -> %04h", $time, ra_q, RDATA);
    end
    rd_q <= (RE === 1'b1 && RCLKE === 1'b1);
    ra_q <= RADDR;
  end

  a_no_row_conflict: assert property (@(posedge RCLK)
    !(RE === 1'b1 && RCLKE === 1'b1 && WE === 1'b1 && WCLKE === 1'b1 && RADDR[7:0] === WADDR[7:0]))
    else $error("%m: a row is read and written in the same clock (read address %0d, write address %0d)", RADDR, WADDR);
endmodule
