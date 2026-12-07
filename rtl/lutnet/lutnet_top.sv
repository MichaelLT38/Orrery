// LUT-network bitstream: the trained truth tables as logic. Same link pins as the NPU (sck 15, mosi 14,
// miso 17 tri-stated unless replying). Pin 16 (flash CS#) is not used (R8 keeps it high).
// LED: the colour in the CONTROL register (blue after reset); each RUN shows red (0.4 s) then green (0.3 s). Pin-to-colour as observed: 39 r, 40 g, 41 b.
module lutnet_top (
  input  wire sck,
  input  wire mosi,
  inout  wire miso,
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
  logic [1:0]  led_state;

  lutnet_core u_core (.clk, .rst_n, .sck, .mosi, .miso (miso_d), .miso_oe,
                       .s_rx_data ('0), .s_rx_valid (1'b0), .s_rx_ready (), .s_tx_data (), .s_tx_valid (), .s_tx_ready (1'b0),
                       .led_color, .reboot (), .frame_cnt, .err_cnt, .led_state);
  // activity overrides the PC's colour: red = thinking, green = decided (led_activity)
  wire [2:0] led_show = (led_state == 2'd1) ? 3'b001 : (led_state == 2'd2) ? 3'b010 : led_color;   // {b,g,r}

  assign miso = miso_oe ? miso_d : 1'bz;

  logic [7:0] pwm_cnt;
  always_ff @(posedge clk) pwm_cnt <= pwm_cnt + 1'b1;
  wire pwm = (pwm_cnt < 8'd16);
  RGB #(.CURRENT_MODE("1"), .RGB0_CURRENT("0b000001"), .RGB1_CURRENT("0b000001"), .RGB2_CURRENT("0b000001")) u_rgb (
    .CURREN(1'b1), .RGBLEDEN(1'b1),
    .RGB0PWM(led_show[0] & pwm), .RGB1PWM(led_show[1] & pwm), .RGB2PWM(led_show[2] & pwm),
    .RGB0(led_r), .RGB1(led_g), .RGB2(led_b));
endmodule
