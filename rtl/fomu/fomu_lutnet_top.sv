// Top level of the LUT network on a Fomu (PVT): the USB link of fomu_usb and lutnet_core. The
// network is the smaller one of model/lutnet_fomu: the one of the UPduino does not fit beside the
// USB core. Status light and reboot as in fomu_npu_top.
module fomu_lutnet_top (
  input  wire clki,                     // 48 MHz
  inout  wire usb_dp,
  inout  wire usb_dn,
  output wire usb_dp_pu,
  output wire rgb0,
  output wire rgb1,
  output wire rgb2
);
  logic       clk24, rst_n, configured;
  logic [7:0] rx_data, tx_data;
  logic       rx_valid, rx_ready, tx_valid, tx_ready;
  fomu_usb u_usb (.clki, .usb_dp, .usb_dn, .usb_dp_pu, .clk24, .rst_n,
                  .rx_data, .rx_valid, .rx_ready, .tx_data, .tx_valid, .tx_ready, .configured);

  logic [2:0]  led_color;
  logic [15:0] frame_cnt, err_cnt;
  logic [1:0]  led_state;
  logic        reboot;
  lutnet_core #(.STREAM(1'b1)) u_core (
    .clk (clk24), .rst_n, .sck (1'b0), .mosi (1'b0), .miso (), .miso_oe (),
    .s_rx_data (rx_data), .s_rx_valid (rx_valid), .s_rx_ready (rx_ready),
    .s_tx_data (tx_data), .s_tx_valid (tx_valid), .s_tx_ready (tx_ready),
    .led_color, .reboot, .frame_cnt, .err_cnt, .led_state);

  fomu_led    u_led    (.led_state, .led_color, .rgb0, .rgb1, .rgb2);
  fomu_reboot u_reboot (.clk (clk24), .rst_n, .request (reboot));
endmodule
