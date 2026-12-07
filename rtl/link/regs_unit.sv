// The registers region (REGS): sixteen read-only words and the CONTROL register.
//
// The registers are 32 bits wide and the link reads one byte at a time. Several of them are
// counters that keep running. If each byte were sampled when it is read, a counter could carry
// between two of its bytes and the PC would see a value that never existed. A whole word is
// therefore captured when its first byte is read, and the other three bytes come from that copy.
// The link accepts an access to REGS only if it starts at a multiple of 4.
//
// Timing is that of a memory: the byte is valid from the clock after `req`.
module regs_unit
  import orrery_pkg::*;
(
  input  logic         clk,
  input  logic         rst_n,
  input  logic [31:0]  word [16],      // registers 0 to 15, by word index (REG_ID, REG_VERSION, ...)
  input  logic         req,            // a host access to REGS in this clock
  input  logic         we,
  input  logic [6:0]   offset,
  input  logic [7:0]   wdata,
  output logic [7:0]   rdata,
  output reg_control_t control
);
  logic [31:0] copy;
  logic [1:0]  lane;
  wire  [4:0]  index = offset[6:2];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      copy    <= '0;
      lane    <= '0;
      control <= '{led_rgb: 3'b100, default: '0};      // blue: the link is idle
    end else if (req) begin
      lane <= offset[1:0];
      if (!we && offset[1:0] == 2'd0)
        copy <= (index == 5'(REG_CONTROL)) ? 32'(control) : index[4] ? 32'd0 : word[index[3:0]];
      if (we && index == 5'(REG_CONTROL) && offset[1:0] == 2'd0) begin
        control.led_rgb <= wdata[2:0];
        control.reboot  <= wdata[3];         // stays set: the board's boot loader takes over (Fomu)
      end
    end
  end
  assign rdata = copy[8*lane +: 8];
endmodule
