// The Fomu's side of the link: its 48 MHz oscillator, the clock of the design, the resets, and a
// USB serial port (CDC-ACM) in the fabric that delivers a byte stream to the link.
//
// The FPGA of a Fomu is wired to the USB connector directly. The USB core (rtl/fomu/usb_cdc,
// MIT licence) samples D+ and D- four times per bit at 48 MHz. The design itself runs at 24 MHz,
// half of the oscillator, and the core hands bytes across the two clock domains itself
// (USE_APP_CLK). The pin USB_DP_PU switches the 1.5 kOhm pull-up on D+, which tells the PC that a
// full-speed device is present.
module fomu_usb #(
  parameter logic [15:0] VID = 16'h1209,
  parameter logic [15:0] PID = 16'h0001      // pid.codes test PID: a placeholder
) (
  input  wire        clki,           // 48 MHz
  inout  wire        usb_dp,
  inout  wire        usb_dn,
  output wire        usb_dp_pu,
  output logic       clk24,          // the clock of the design
  output logic       rst_n,          // its reset, released after 8 clocks
  // the byte stream, in the 24 MHz domain
  output logic [7:0] rx_data,
  output logic       rx_valid,
  input  logic       rx_ready,
  input  logic [7:0] tx_data,
  input  logic       tx_valid,
  output logic       tx_ready,
  output logic       configured      // the PC has configured the device
);
  // ---------------- clocks and resets ----------------
  wire clk48 = clki;
  logic div = 1'b0;
  always_ff @(posedge clk48) div <= ~div;
  assign clk24 = div;

  logic [3:0] por48 = 4'd0, por24 = 4'd0;
  always_ff @(posedge clk48) if (!por48[3]) por48 <= por48 + 1'b1;
  always_ff @(posedge clk24) if (!por24[3]) por24 <= por24 + 1'b1;
  wire rst48_n = por48[3];
  assign rst_n = por24[3];

  // ---------------- the USB core ----------------
  logic dp_pu, tx_en, dp_tx, dn_tx;
  usb_cdc #(
    .VENDORID (VID), .PRODUCTID (PID),
    .IN_BULK_MAXPACKETSIZE ('d8), .OUT_BULK_MAXPACKETSIZE ('d8),
    .BIT_SAMPLES ('d4), .USE_APP_CLK (1), .APP_CLK_FREQ (24)
  ) u_cdc (
    .clk_i (clk48), .rstn_i (rst48_n), .app_clk_i (clk24),
    .out_data_o (rx_data), .out_valid_o (rx_valid), .out_ready_i (rx_ready),
    .in_data_i (tx_data), .in_valid_i (tx_valid), .in_ready_o (tx_ready),
    .frame_o (), .configured_o (configured),
    .dp_pu_o (dp_pu), .tx_en_o (tx_en), .dp_tx_o (dp_tx), .dn_tx_o (dn_tx),
    .dp_rx_i (usb_dp), .dn_rx_i (usb_dn)
  );

  // the core drives the bus only while it sends; the pull-up is driven high or left open
  assign usb_dp    = tx_en ? dp_tx : 1'bz;
  assign usb_dn    = tx_en ? dn_tx : 1'bz;
  assign usb_dp_pu = dp_pu ? 1'b1 : 1'bz;
endmodule
