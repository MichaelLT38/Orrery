// BNN bitstream: host link + memories + sequencer + XNOR-popcount engine.
// The INT8 MATVEC engine and flash boot are left out: both engines together need ~99 % of
// the UP5K's LUT4s and miss timing. Same pins and constraints as npu_top.
module npu_bnn_top (
  inout  wire sck,
  inout  wire mosi,
  inout  wire miso,
  inout  wire fcs,
  output wire led_r,
  output wire led_g,
  output wire led_b
);
  npu_top #(.HAS_MATVEC(1'b0), .HAS_BNN(1'b1), .HAS_DUAL(1'b0), .HAS_STAGE(1'b0), .HAS_BOOT(1'b0)) u_top (.*);
endmodule
