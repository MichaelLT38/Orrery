// Simple dual-port RAM made of iCE40 block RAMs (EBR): one write port and one read port.
//
//   write: `we` with `waddr` and `wdata`. The word is stored at the clock edge.
//   read:  `re` with `raddr`. `rdata` shows the word in the next clock, and only in that clock.
//
// Two rules for the user. Both are checked in simulation.
//   1. Do not read and write the same row in one clock. An EBR is physically 256 rows of 16
//      bits. In a RAM of up to 256 words a row is one address. In a deeper RAM the EBR uses the
//      upper address bits to select bits inside a row, so all addresses with the same low 8 bits
//      share a row. The device defines no read data for a row that is written in the same clock,
//      whichever of its bits are written: Lattice's model of the EBR returns X for the whole
//      row. This module reports an error as well.
//   2. Use `rdata` only in the clock after a read. Lattice's model holds the last word in the
//      other clocks, but Synplify does not rely on that: when a design asks for a held output it
//      adds its own register. In simulation `rdata` is X in every clock that does not follow a
//      read, so a design that uses it there fails its tests.
//
// Why the EBR is instantiated and not inferred from an array. Inference gave two results that
// this design does not want. For "if (re) rdata <= mem[raddr]" Synplify left the EBR reading in
// every clock and put a holding register and a multiplexer behind each data bit. And it turns
// delay lines into RAMs on its own, with one address read and written in every clock, which
// breaks rule 1 (warning FX107). With no inferred RAM left in the design, any FX107 in a build
// is such a RAM, and tools/build.lua refuses the build. Here `re` drives the read-enable pin
// of the EBR and nothing is added.
//
// One EBR holds 4,096 bits as 256 x 16, 512 x 8, 1,024 x 4 or 2,048 x 2. The module picks the
// widest shape that is deep enough and uses as many EBRs as the word needs. In the three narrow
// shapes the EBR uses some of its 16 data pins: every second pin from pin 0 for 8 bits, every
// fourth from pin 1 for 4 bits, every eighth from pin 3 for 2 bits.
module ram_dp #(
  parameter int W     = 8,
  parameter int DEPTH = 128          // at most 2,048
) (
  input  logic                     clk,
  input  logic                     we,
  input  logic [$clog2(DEPTH)-1:0] waddr,
  input  logic [W-1:0]             wdata,
  input  logic                     re,
  input  logic [$clog2(DEPTH)-1:0] raddr,
  output logic [W-1:0]             rdata
);
  localparam int DW    = (DEPTH <= 256) ? 16 : (DEPTH <= 512) ? 8 : (DEPTH <= 1024) ? 4 : 2;   // data bits per EBR
  localparam int N     = (W + DW - 1) / DW;                                                    // number of EBRs
  localparam int STEP  = 16 / DW;                                  // distance between the data pins in use
  localparam int FIRST = (DW == 4) ? 1 : (DW == 2) ? 3 : 0;        // the first data pin in use
  localparam int RB    = ($clog2(DEPTH) < 8) ? $clog2(DEPTH) : 8;  // the address bits that select the row

  wire [10:0]      aw = 11'(waddr);
  wire [10:0]      ar = 11'(raddr);
  wire [N*DW-1:0]  d  = (N*DW)'(wdata);
  logic [N*DW-1:0] q;

  `define RAM_DP_PINS (.DI(di), .ADW(aw), .ADR(ar), .CKW(clk), .CKR(clk), .CEW(1'b1), .CER(1'b1), \
                       .WE(we), .RE(re), .MASK_N(16'h0000), .DO(dout))
  for (genvar i = 0; i < N; i++) begin : g_ebr
    logic [15:0] di;
    wire  [15:0] dout;
    always_comb begin
      di = '0;
      for (int k = 0; k < DW; k++) di[STEP*k + FIRST] = d[i*DW + k];
    end
    for (genvar k = 0; k < DW; k++) begin : g_q
      assign q[i*DW + k] = dout[STEP*k + FIRST];
    end
    if (DW == 16)     begin : g_16 PDP4K #(.DATA_WIDTH_W("16"), .DATA_WIDTH_R("16")) u_ebr `RAM_DP_PINS; end
    else if (DW == 8) begin : g_8  PDP4K #(.DATA_WIDTH_W("8"),  .DATA_WIDTH_R("8"))  u_ebr `RAM_DP_PINS; end
    else if (DW == 4) begin : g_4  PDP4K #(.DATA_WIDTH_W("4"),  .DATA_WIDTH_R("4"))  u_ebr `RAM_DP_PINS; end
    else              begin : g_2  PDP4K #(.DATA_WIDTH_W("2"),  .DATA_WIDTH_R("2"))  u_ebr `RAM_DP_PINS; end
  end
  `undef RAM_DP_PINS

  // synthesis translate_off
  logic read_q = 1'b0;               // the previous clock was a read
  always_ff @(posedge clk) begin
    read_q <= re;
    if (we && re && waddr[RB-1:0] == raddr[RB-1:0])                    // rule 1
      $error("%m: address %0d is read while address %0d, in the same row, is written; the read data is undefined", raddr, waddr);
  end
  initial if (DEPTH > 2048) $fatal(1, "%m: DEPTH %0d is more than one EBR can address (2,048)", DEPTH);
  // synthesis translate_on

  assign rdata = q[W-1:0]
  // synthesis translate_off
                 ^ (read_q ? '0 : 'x)                                  // rule 2
  // synthesis translate_on
                 ;
endmodule
