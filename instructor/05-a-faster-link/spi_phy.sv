// Lab 5, a solution: the physical layer of the link with SCK as a clock.
//
// The shift registers run on SCK itself: MOSI is taken at the rising edge, and MISO changes at
// the falling edge, half a bit before the PC samples it. No bit has to last several clocks of
// the chip any more. What remains to be carried between SCK and the chip's clock happens once
// per byte:
//
//   SCK to clk   A received byte waits in rx_hold, and rx_tog changes its level. The chip
//                synchronises the level, and takes the byte when it sees the change. The byte
//                has been stable for two clocks by then and stays stable for a whole byte.
//                The sync word is reported in the same way (sync_tog), and so is the moment at
//                which the send register was loaded (ld_tog).
//   clk to SCK   The next byte to send waits in tx_hold with have_next. SCK reads both at one
//                moment only, the falling edge after the last bit of a byte. The chip changes
//                them only in the five clocks after it has seen that moment pass (ld_tog), so
//                they are stable when the next such edge comes, eight bits later.
//                `hunt` is a level and is synchronised with two flip-flops on SCK.
//
// A byte on the wire must last longer than the five clocks of that window, plus the time the
// framer needs between two bytes. With SCK at 10 MHz a byte lasts more than 17 clocks.
module spi_phy
  import orrery_pkg::*;
(
  input  logic       clk,
  input  logic       rst_n,
  input  logic       sck_pin,
  input  logic       mosi_pin,
  output logic       miso,
  output logic       miso_oe,     // drive MISO only while sending a reply
  input  logic       hunt,        // 1 = look for SYNC (and re-align)
  output logic       sync_found,  // 1-cycle pulse
  output logic       rx_valid,    // 1-cycle pulse
  output logic [7:0] rx_byte,
  input  logic       tx_empty,
  input  logic [7:0] tx_dout,
  output logic       tx_pop
);
  // what the chip offers to the send register (written below, in the chip's clock)
  logic [7:0] tx_hold;
  logic       have_next;

  // ================= SCK, rising edge: receive =================
  logic [15:0] hist;
  logic [2:0]  bitcnt;         // 0 after the edge that ended a byte
  logic [1:0]  hunt_s;
  logic        armed;          // a sync word is accepted
  logic [7:0]  rx_hold;
  logic        rx_tog, sync_tog;

  wire [15:0] hist_n = {hist[14:0], mosi_pin};
  wire        match  = hunt_s[1] && armed && (hist_n == LINK_SYNC);

  always_ff @(posedge sck_pin or negedge rst_n) begin
    if (!rst_n) begin
      hist <= '0; bitcnt <= '0; hunt_s <= '1; armed <= 1'b1; rx_hold <= '0; rx_tog <= 1'b0; sync_tog <= 1'b0;
    end else begin
      hunt_s <= {hunt_s[0], hunt};
      hist   <= hist_n;
      // The framer keeps `hunt` high for some clocks after a sync word. The word that was just
      // found must not be found again in those bits, so nothing is accepted until hunt has
      // been seen low.
      if (!hunt_s[1]) armed <= 1'b1;
      if (match) begin
        bitcnt   <= 3'd0;
        sync_tog <= ~sync_tog;
        armed    <= 1'b0;
      end else begin
        bitcnt <= bitcnt + 1'b1;
        if (bitcnt == 3'd7) begin
          rx_hold <= hist_n[7:0];
          rx_tog  <= ~rx_tog;
        end
      end
    end
  end

  // ================= SCK, falling edge: send =================
  logic [7:0] tx_sr;
  logic       loaded_real, ld_tog;
  assign miso = tx_sr[7];

  always_ff @(negedge sck_pin or negedge rst_n) begin
    if (!rst_n) begin
      tx_sr <= LINK_IDLE; loaded_real <= 1'b0; miso_oe <= 1'b0; ld_tog <= 1'b0;
    end else if (bitcnt == 3'd0) begin          // the rising edge before this one ended a byte
      ld_tog <= ~ld_tog;
      if (have_next) begin
        tx_sr       <= tx_hold;
        loaded_real <= 1'b1;
        miso_oe     <= 1'b1;
      end else begin
        tx_sr       <= LINK_IDLE;
        miso_oe     <= loaded_real;             // keep driving ones for one idle byte, then release
        loaded_real <= 1'b0;
      end
    end else begin
      tx_sr <= {tx_sr[6:0], 1'b1};
    end
  end

  // ================= the chip's clock =================
  logic [2:0] rx_s, sync_s, ld_s;               // two flip-flops to synchronise, one to see the change
  logic       pop_d;
  wire rx_event   = rx_s[2]   ^ rx_s[1];
  wire sync_event = sync_s[2] ^ sync_s[1];
  wire ld_event   = ld_s[2]   ^ ld_s[1];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_s <= '0; sync_s <= '0; ld_s <= '0;
      rx_valid <= 1'b0; rx_byte <= '0; sync_found <= 1'b0;
      tx_hold <= LINK_IDLE; have_next <= 1'b0; tx_pop <= 1'b0; pop_d <= 1'b0;
    end else begin
      rx_s   <= {rx_s[1:0], rx_tog};
      sync_s <= {sync_s[1:0], sync_tog};
      ld_s   <= {ld_s[1:0], ld_tog};

      rx_valid   <= rx_event;
      if (rx_event) rx_byte <= rx_hold;
      sync_found <= sync_event;

      // The send register has just been loaded. What was offered is gone, and the next byte is
      // fetched now. The reply queue returns it one clock after the pop.
      tx_pop <= 1'b0;
      pop_d  <= tx_pop;
      if (ld_event) begin
        have_next <= 1'b0;
        if (!tx_empty) tx_pop <= 1'b1;
      end
      if (pop_d) begin
        tx_hold   <= tx_dout;
        have_next <= 1'b1;
      end
    end
  end
endmodule
