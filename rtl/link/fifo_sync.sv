// Synchronous FIFO. The storage is block RAM (rtl/mem/ram_dp.sv), so a read takes one clock:
// `dout` is valid in the clock after a pop, and only in that clock.
//
// A block RAM must not read and write one row in the same clock (ram_dp, rule 1), and a FIFO
// pushes and pops in the same clock at any two of its entries. Two measures keep them apart:
//   - A pop needs the FIFO not to be empty and a push needs it not to be full. In every other
//     state the two pointers address different entries.
//   - A FIFO deeper than 256 entries is built from banks of 256, each in its own block RAM.
//     In one block RAM of 512 entries, entries 256 apart would share a row.
// ram_dp checks the rule in simulation.
module fifo_sync #(
  parameter int W     = 8,
  parameter int DEPTH = 512,
  parameter int ROOM  = 16         // `room` is high while at least this many entries are free
) (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         push,
  input  logic [W-1:0] din,
  input  logic         pop,
  output logic [W-1:0] dout,    // valid in the clock after a pop
  output logic         empty,
  output logic         full,
  output logic         room
);
  localparam int AW = $clog2(DEPTH);

  logic [AW:0]  wptr, rptr;

  wire [AW:0] used = wptr - rptr;
  assign room  = (used <= (AW + 1)'(DEPTH - ROOM));
  assign empty = (wptr == rptr);
  assign full  = (wptr[AW] != rptr[AW]) && (wptr[AW-1:0] == rptr[AW-1:0]);

  wire do_push = push && !full;
  wire do_pop  = pop && !empty;

  localparam int RW = (AW < 8) ? AW : 8;        // address bits inside a bank
  localparam int NB = 1 << (AW - RW);           // banks
  wire [AW-1:0] wbank = wptr[AW-1:0] >> RW;
  wire [AW-1:0] rbank = rptr[AW-1:0] >> RW;
  logic [W-1:0] q [NB];
  for (genvar b = 0; b < NB; b++) begin : g_bank
    ram_dp #(.W(W), .DEPTH(1 << RW)) u_mem (
      .clk,
      .we    (do_push && wbank == AW'(b)),
      .waddr (wptr[RW-1:0]),
      .wdata (din),
      .re    (do_pop && rbank == AW'(b)),
      .raddr (rptr[RW-1:0]),
      .rdata (q[b])
    );
  end
  if (NB == 1) begin : g_one
    assign dout = q[0];
  end else begin : g_mux
    logic [AW-RW-1:0] rbank_q;                  // the bank of the last pop
    always_ff @(posedge clk) if (do_pop) rbank_q <= rbank[AW-RW-1:0];
    assign dout = q[rbank_q];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wptr <= '0;
      rptr <= '0;
    end else begin
      if (do_push) wptr <= wptr + 1'b1;
      if (do_pop)  rptr <= rptr + 1'b1;
    end
  end
endmodule
