// The physical layer of the link: an SPI slave (mode 0) that samples SCK and MOSI with the
// chip's own clock. It has no chip select: the board's chip-select line belongs to the flash and
// must stay high. The start of a byte is found from a 16-bit synchronisation word, at any bit
// offset, while `hunt` is high.
//
// Timing
//   - MOSI is taken when the synchronised SCK shows a rising edge.
//   - MISO changes two to three clocks after a rising edge of SCK, and the PC samples it at the
//     next rising edge. One bit on the wire must therefore last more than three clocks of the
//     chip. tools/link_margin.lua finds this limit in simulation. The PC uses 5 MHz, which is
//     4.3 clocks per bit when the oscillator is 10 % slow.
//   - The first bit of a byte is presented at the last rising edge of the byte before it.
//   - The next byte to send is fetched from the reply queue at bit 5, so the queue's read, which
//     takes one clock, is over when the byte is needed.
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

  // 2-FF synchronisers (+1 stage of SCK history for edge detection)
  logic [2:0] sck_s;
  logic [1:0] mosi_s;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sck_s  <= '0;
      mosi_s <= '0;
    end else begin
      sck_s  <= {sck_s[1:0], sck_pin};
      mosi_s <= {mosi_s[0], mosi_pin};
    end
  end
  wire sck_rise = sck_s[1] & ~sck_s[2];
  wire mosi_b   = mosi_s[1];

  logic [15:0] hist;
  logic [2:0]  bitcnt;
  logic [7:0]  tx_sr;
  logic [7:0]  tx_next;
  logic        have_next;
  logic        pop_d;
  logic        loaded_real;

  wire [15:0] hist_n   = {hist[14:0], mosi_b};
  wire        match    = hunt && (hist_n == LINK_SYNC);
  wire        boundary = match || (bitcnt == 3'd7);   // this edge ends a byte

  assign miso = tx_sr[7];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hist        <= '0;
      bitcnt      <= '0;
      rx_valid    <= 1'b0;
      rx_byte     <= '0;
      sync_found  <= 1'b0;
      tx_sr       <= LINK_IDLE;
      tx_next     <= LINK_IDLE;
      have_next   <= 1'b0;
      pop_d       <= 1'b0;
      tx_pop      <= 1'b0;
      loaded_real <= 1'b0;
      miso_oe     <= 1'b0;
    end else begin
      rx_valid   <= 1'b0;
      sync_found <= 1'b0;
      tx_pop     <= 1'b0;
      pop_d      <= tx_pop;
      if (pop_d) begin
        tx_next   <= tx_dout;
        have_next <= 1'b1;
      end

      if (sck_rise) begin
        hist <= hist_n;

        // ---------------- RX ----------------
        if (match) begin
          bitcnt     <= 3'd0;
          sync_found <= 1'b1;
        end else begin
          bitcnt <= bitcnt + 1'b1;
          if (bitcnt == 3'd7) begin
            rx_valid <= 1'b1;
            rx_byte  <= hist_n[7:0];
          end
        end

        // ---------------- TX ----------------
        if (boundary) begin
          if (have_next) begin
            tx_sr       <= tx_next;
            have_next   <= 1'b0;
            loaded_real <= 1'b1;
            miso_oe     <= 1'b1;
          end else begin
            tx_sr       <= LINK_IDLE;
            miso_oe     <= loaded_real;   // keep driving 1s for one idle byte, then release
            loaded_real <= 1'b0;
          end
        end else begin
          tx_sr <= {tx_sr[6:0], 1'b1};
        end

        // fetch the next TX byte early (bit 5) to hide FIFO read latency
        if (!match && bitcnt == 3'd5 && !have_next && !tx_empty && !pop_d && !tx_pop)
          tx_pop <= 1'b1;
      end
    end
  end

endmodule
