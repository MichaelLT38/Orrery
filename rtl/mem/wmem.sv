// Weight memory: the four single-port RAMs (SP256K) side by side, 16,384 rows of 64 bits, 128 KB.
// Byte lane L of a row is bits [8L+7:8L]. RAM k holds lanes 2k (its data bits 7 to 0) and 2k+1
// (bits 15 to 8). MASKWE is the RAM's write enable per four bits (1 = write), so one byte lane of
// a row can be written alone.
// A read returns its data in the clock after `re`.
// The bitstream cannot set the contents of these RAMs. They are undefined after power-up.
module wmem (
  input  logic        clk,
  input  logic [13:0] row,
  input  logic        re,
  input  logic [7:0]  be,       // per-byte-lane write enable
  input  logic [63:0] wdata,
  output logic [63:0] rdata
);
  for (genvar k = 0; k < 4; k++) begin : g_blk
    wire we_k = be[2*k] | be[2*k+1];
    SP256K u_sp (
      .AD       (row),
      .DI       (wdata[16*k +: 16]),
      .MASKWE   ({be[2*k+1], be[2*k+1], be[2*k], be[2*k]}),
      .WE       (we_k),
      .CS       (re | we_k),
      .CK       (clk),
      .STDBY    (1'b0),
      .SLEEP    (1'b0),
      .PWROFF_N (1'b1),
      .DO       (rdata[16*k +: 16])
    );
  end
endmodule
