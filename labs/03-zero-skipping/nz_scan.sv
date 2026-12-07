// Lab 3: the positions of the ones of a 64-bit row, one per clock, lowest first. Write the body
// of this module. The handout gives its timing.
module nz_scan (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        load,       // take a new row; only while valid is low or last is high
  input  logic [63:0] row,
  output logic        valid,      // index is the position of a one
  output logic [5:0]  index,
  output logic        last        // with valid: the last one of this row
);
  // your code

  assign valid = 1'b0;
  assign index = '0;
  assign last  = 1'b0;
endmodule
