// Lab 3, a solution: the positions of the ones of a 64-bit row, one per clock, lowest first.
//
// `rem` holds the ones that have not been reported. The position of the lowest is found with a
// priority encoder, and rem & (rem - 1) is rem without its lowest one, so the next position is
// ready in the next clock.
module nz_scan (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        load,       // take a new row; only while valid is low or last is high
  input  logic [63:0] row,
  output logic        valid,      // index is the position of a one
  output logic [5:0]  index,
  output logic        last        // with valid: the last one of this row
);
  logic [63:0] rem;
  wire  [63:0] rest = rem & (rem - 64'd1);      // without the lowest one

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)    rem <= '0;
    else if (load) rem <= row;
    else           rem <= rest;
  end

  assign valid = |rem;
  assign last  = valid && (rest == '0);
  always_comb begin
    index = '0;
    for (int i = 63; i >= 0; i--) if (rem[i]) index = 6'(i);     // the lowest set position wins
  end
endmodule
