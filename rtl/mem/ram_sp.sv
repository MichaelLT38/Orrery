// Single-port RAM made of iCE40 block RAMs: one address for both directions. A clock either
// writes (`we` high) or reads (`we` low). `rdata` shows the word read in the previous clock, and
// has no defined value in the clock after a write.
//
// It is ram_dp with both ports on one address and the read port switched off during a write.
// A block RAM defines no read data for a row that is written in the same clock, and with one
// address that would be every write. See ram_dp.sv for the two rules and their checks.
module ram_sp #(
  parameter int W     = 8,
  parameter int DEPTH = 1024         // at most 2,048
) (
  input  logic                     clk,
  input  logic                     we,
  input  logic [$clog2(DEPTH)-1:0] addr,
  input  logic [W-1:0]             wdata,
  output logic [W-1:0]             rdata
);
  ram_dp #(.W(W), .DEPTH(DEPTH)) u_ram (
    .clk,
    .we,
    .waddr (addr),
    .wdata,
    .re    (!we),
    .raddr (addr),
    .rdata
  );
endmodule
