// Top level of the NPU designs on a Fomu (PVT): the USB link of fomu_usb and npu_core with the
// engines that the parameters select. The defaults are the INT8 design. There is no boot loader
// for the model: the flash belongs to the Fomu's own boot loader, Foboot, and the PC loads the
// model over USB.
//
// Status light: as on the UPduino designs without a boot loader. The colour in the CONTROL
// register (blue after reset); while a program runs red, then green when it has its answer
// (led_activity). The Fomu PVT has green on RGB0, red on RGB1 and blue on RGB2.
//
// CONTROL.reboot starts Foboot again, by a warm boot to image 0, about 11 ms after the write, so
// that the reply to the write still reaches the PC. The PC can then load another design.
module fomu_npu_top #(
  parameter bit HAS_MATVEC = 1'b1,
  parameter bit HAS_BNN    = 1'b0,
  parameter bit HAS_CONV   = 1'b0,
  parameter bit HAS_DUAL   = 1'b1,      // two images per pass: not with HAS_CONV
  parameter bit HAS_STAGE  = 1'b1
) (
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
  logic [1:0]  led_state, boot_status;
  logic        boot_done, reboot;
  logic [11:0] boot_pass, boot_total;
  npu_core #(.HAS_BOOT(1'b0), .HAS_MATVEC(HAS_MATVEC), .HAS_BNN(HAS_BNN), .HAS_CONV(HAS_CONV), .HAS_DUAL(HAS_DUAL),
             .HAS_STAGE(HAS_STAGE), .STREAM(1'b1)) u_core (
    .clk (clk24), .rst_n,
    .sck (1'b0), .mosi (1'b0), .miso (), .miso_oe (),
    .s_rx_data (rx_data), .s_rx_valid (rx_valid), .s_rx_ready (rx_ready),
    .s_tx_data (tx_data), .s_tx_valid (tx_valid), .s_tx_ready (tx_ready),
    .led_color, .reboot, .frame_cnt, .err_cnt,
    .boot_spi_active (), .boot_spi_sck (), .boot_spi_mosi (), .boot_spi_cs_n (), .boot_spi_miso (1'b1),
    .boot_done, .boot_status, .boot_pass, .boot_total,
    .led_state
  );

  fomu_led    u_led    (.led_state, .led_color, .rgb0, .rgb1, .rgb2);
  fomu_reboot u_reboot (.clk (clk24), .rst_n, .request (reboot));
endmodule

