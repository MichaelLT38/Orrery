// CNN bitstream: host link + memories + sequencer + the 8-PE array shared by the INT8
// MATVEC engine (output-stationary, broadcast) and the conv engine (weight-stationary, systolic).
// No flash boot and no BNN engine. Same pins and constraints as npu_top.
module npu_cnn_top (
  inout  wire sck,
  inout  wire mosi,
  inout  wire miso,
  inout  wire fcs,
  output wire led_r,
  output wire led_g,
  output wire led_b
);
  npu_top #(.HAS_MATVEC(1'b1), .HAS_BNN(1'b0), .HAS_CONV(1'b1), .HAS_DUAL(1'b0), .HAS_STAGE(1'b0), .HAS_BOOT(1'b0)) u_top (.*);
endmodule
