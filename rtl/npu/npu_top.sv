// Top level of the NPU bitstreams: oscillator, power-on reset, the pins, the status light, and
// npu_core with the engines that the parameters select.
// The four FT232H/flash pins are shared between the boot SPI master and the host link:
//   pin 15  sck   boot: SCK out          link: SCK in  (from FT232H ADBUS0)
//   pin 14  mosi  boot: MOSI out (DI)    link: MOSI in (ADBUS1, via R12)
//   pin 17  miso  boot: MISO in (DO)     link: MISO out, tri-stated unless replying (via R13)
//   pin 16  fcs   boot: flash CS# out    link: not driven (R8 pull-up keeps the flash off)
// While booting (~0.1 s after configuration) the PC must not drive these pins; the tools
// release them before letting the FPGA configure (host/orrery/flash.lua).
// LED: boot result (green = self test all pass, red = some fail, blue = no model in flash)
// until the PC sends its first frame; then the colour in the CONTROL register (blue by default), except
// that an inference shows red (thinking, at least 0.4 s) and then green (decided, 0.3 s).
// Pin-to-colour mapping as observed on the board: 39 = red, 40 = green, 41 = blue.
module npu_top #(
  parameter bit HAS_MATVEC = 1'b1,
  parameter bit HAS_BNN    = 1'b0,      // both engines together need ~99 % LUT4: one per bitstream
  parameter bit HAS_CONV   = 1'b0,      // systolic conv engine (npu_cnn bitstream)
  parameter bit HAS_DUAL   = 1'b1,      // dual 8x8 MAC16s: batch-2 MATVEC (npu bitstream; not with HAS_CONV)
  parameter bit HAS_STAGE  = 1'b1,      // input staging buffer: streaming RUNs (npu bitstream)
  parameter bit HAS_BOOT   = 1'b1
) (
  inout  wire sck,
  inout  wire mosi,
  inout  wire miso,
  inout  wire fcs,
  output wire led_r,
  output wire led_g,
  output wire led_b
);
  logic clk;
  HSOSC #(.CLKHF_DIV("0b01")) u_osc (.CLKHFPU(1'b1), .CLKHFEN(1'b1), .CLKHF(clk));  // 24 MHz

  logic [3:0] por_cnt = 4'd0;
  always_ff @(posedge clk) if (!por_cnt[3]) por_cnt <= por_cnt + 1'b1;
  wire rst_n = por_cnt[3];

  logic        miso_d, miso_oe;
  logic [2:0]  led_color;
  logic [15:0] frame_cnt, err_cnt;
  logic        b_active, b_sck, b_mosi, b_cs_n, b_done;
  logic [1:0]  b_status;
  logic [11:0] b_pass, b_total;
  logic [1:0]  led_state;

  npu_core #(.HAS_BOOT(HAS_BOOT), .HAS_MATVEC(HAS_MATVEC), .HAS_BNN(HAS_BNN), .HAS_CONV(HAS_CONV), .HAS_DUAL(HAS_DUAL), .HAS_STAGE(HAS_STAGE)) u_core (
    .clk, .rst_n,
    .sck  (b_active ? 1'b0 : sck),
    .mosi (b_active ? 1'b0 : mosi),
    .miso (miso_d), .miso_oe,
    .s_rx_data ('0), .s_rx_valid (1'b0), .s_rx_ready (), .s_tx_data (), .s_tx_valid (), .s_tx_ready (1'b0),
    .reboot (),
    .led_color, .frame_cnt, .err_cnt,
    .boot_spi_active (b_active),
    .boot_spi_sck    (b_sck),
    .boot_spi_mosi   (b_mosi),
    .boot_spi_cs_n   (b_cs_n),
    .boot_spi_miso   (miso),
    .boot_done       (b_done),
    .boot_status     (b_status),
    .boot_pass       (b_pass),
    .boot_total      (b_total),
    .led_state
  );

  assign sck  = b_active ? b_sck  : 1'bz;
  assign mosi = b_active ? b_mosi : 1'bz;
  assign fcs  = b_active ? b_cs_n : 1'bz;
  assign miso = (!b_active && miso_oe) ? miso_d : 1'bz;

  // LED colour: boot result until the host has talked to us
  logic [2:0] boot_led;
  always_comb begin
    if (!b_done)                                   boot_led = 3'b011;   // yellow: booting
    else if (b_status == 2'd2)                     boot_led = 3'b100;   // blue: no model
    else if (b_total != 12'd0 && b_pass == b_total) boot_led = 3'b010;  // green: self test passed
    else if (b_total == 12'd0)                     boot_led = 3'b110;   // cyan: model, no test set
    else                                           boot_led = 3'b001;   // red: self test failed
  end
  // after boot: activity overrides the PC's colour; red = thinking, green = decided (led_activity)
  wire [2:0] act_led  = (led_state == 2'd1) ? 3'b001 : (led_state == 2'd2) ? 3'b010 : led_color;   // {b,g,r}
  wire [2:0] led_show = (HAS_BOOT && frame_cnt == 16'd0) ? boot_led : act_led;

  // dim LED: ~6 % PWM at 2 mA
  logic [7:0] pwm_cnt;
  always_ff @(posedge clk) pwm_cnt <= pwm_cnt + 1'b1;
  wire pwm = (pwm_cnt < 8'd16);

  RGB #(
    .CURRENT_MODE ("1"),
    .RGB0_CURRENT ("0b000001"),
    .RGB1_CURRENT ("0b000001"),
    .RGB2_CURRENT ("0b000001")
  ) u_rgb (
    .CURREN   (1'b1),
    .RGBLEDEN (1'b1),
    .RGB0PWM  (led_show[0] & pwm),   // red   (pin 39, observed)
    .RGB1PWM  (led_show[1] & pwm),   // green (pin 40, observed)
    .RGB2PWM  (led_show[2] & pwm),   // blue  (pin 41, observed)
    .RGB0     (led_r),
    .RGB1     (led_g),
    .RGB2     (led_b)
  );
endmodule
