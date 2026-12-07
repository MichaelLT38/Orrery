// The parts of the Fomu designs besides the USB link (fomu_usb.sv): the status light and the
// return to the boot loader.

// The status light of the Fomu designs: activity overrides the PC's colour, as on the UPduino.
// The Fomu's LED sits inside its plastic case, so it is lit all the time at 4 mA per colour
// (half-current mode, as in the Fomu project's own examples), where the UPduino's open LED is
// lit 6 % of the time at 2 mA.
module fomu_led (
  input  wire [1:0] led_state,          // 0 idle, 1 working, 2 ready (led_activity)
  input  wire [2:0] led_color,          // {b, g, r}
  output wire       rgb0,
  output wire       rgb1,
  output wire       rgb2
);
  wire [2:0] show = (led_state == 2'd1) ? 3'b001 : (led_state == 2'd2) ? 3'b010 : led_color;   // {b, g, r}
  RGB #(.CURRENT_MODE("1"), .RGB0_CURRENT("0b000011"), .RGB1_CURRENT("0b000011"), .RGB2_CURRENT("0b000011")) u_rgb (
    .CURREN(1'b1), .RGBLEDEN(1'b1),
    .RGB0PWM(show[1]),                  // green
    .RGB1PWM(show[0]),                  // red
    .RGB2PWM(show[2]),                  // blue
    .RGB0(rgb0), .RGB1(rgb1), .RGB2(rgb2));
endmodule

// A warm boot to image 0, which is Foboot on a Fomu, 2^18 clocks (11 ms at 24 MHz) after the
// request, so that the reply to the request has left over USB.
module fomu_reboot (
  input wire clk,
  input wire rst_n,
  input wire request
);
  logic [18:0] wait_cnt;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n)                          wait_cnt <= '0;
    else if (request && !wait_cnt[18])   wait_cnt <= wait_cnt + 1'b1;
  WARMBOOT u_warm (.BOOT (wait_cnt[18]), .S1 (1'b0), .S0 (1'b0));
endmodule
