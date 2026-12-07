// The physical layer of the link for a byte stream, such as the USB serial port of a Fomu. It
// offers the framer what spi_phy offers: received bytes, the sync word, and the next reply byte.
//
//   - A byte from the stream is passed on at most once every GAP clocks. The framer was designed
//     for a link on which a byte lasts more than 30 clocks (link_framer.sv), and a USB packet
//     delivers its bytes back to back.
//   - A byte is taken from the stream only while the framer takes bytes (rx_open) and the reply
//     queue has room for a whole reply, 260 bytes (tx_room, link_core.sv). On SPI the PC's filler
//     keeps the next frame away while a reply is made and drains the queue at a fixed rate; a
//     stream has no filler, the PC sends frames back to back, and USB may return the replies more
//     slowly than the framer makes them. Holding the byte back makes the USB core refuse further
//     data (NAK) until the framer is ready and the reply to the frame will fit.
//   - While `hunt` is high, a byte C3 that follows a byte A5 is reported as sync_found and not as
//     data. On a byte stream the sync word is aligned to bytes, so no bit offset has to be found.
//   - Reply bytes are taken from the reply queue one at a time and offered to the stream until it
//     accepts them. The queue returns a byte one clock after the pop.
module stream_phy
  import orrery_pkg::*;
#(
  parameter int GAP = 32
) (
  input  logic       clk,
  input  logic       rst_n,
  // the stream
  input  logic [7:0] s_rx_data,     // from the PC
  input  logic       s_rx_valid,
  output logic       s_rx_ready,
  output logic [7:0] s_tx_data,     // to the PC
  output logic       s_tx_valid,
  input  logic       s_tx_ready,
  // the framer and the reply queue, as with spi_phy
  input  logic       hunt,
  input  logic       rx_open,       // the framer takes a byte
  output logic       sync_found,    // 1-cycle pulse
  output logic       rx_valid,      // 1-cycle pulse
  output logic [7:0] rx_byte,
  input  logic       tx_empty,
  input  logic       tx_room,       // the reply queue can take a whole reply
  input  logic [7:0] tx_dout,
  output logic       tx_pop
);
  // ---------------- receive ----------------
  logic [$clog2(GAP)-1:0] wait_cnt;
  logic                   after_a5;          // the byte before was the first byte of the sync word
  // GAP is longer than the two clocks the framer needs to show the state that follows a byte
  assign s_rx_ready = (wait_cnt == '0) && rx_open && tx_room;
  wire take = s_rx_valid && s_rx_ready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wait_cnt <= '0; after_a5 <= 1'b0; sync_found <= 1'b0; rx_valid <= 1'b0; rx_byte <= '0;
    end else begin
      sync_found <= 1'b0;
      rx_valid   <= 1'b0;
      if (wait_cnt != '0) wait_cnt <= wait_cnt - 1'b1;
      if (take) begin
        wait_cnt <= $bits(wait_cnt)'(GAP - 1);
        if (hunt && after_a5 && s_rx_data == LINK_SYNC[7:0]) begin
          sync_found <= 1'b1;
          after_a5   <= 1'b0;
        end else begin
          rx_valid <= 1'b1;
          rx_byte  <= s_rx_data;
          after_a5 <= (s_rx_data == LINK_SYNC[15:8]);
        end
      end
    end
  end

  // ---------------- send ----------------
  logic have, pop_d;
  assign s_tx_valid = have;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      have <= 1'b0; pop_d <= 1'b0; tx_pop <= 1'b0; s_tx_data <= '0;
    end else begin
      tx_pop <= 1'b0;
      pop_d  <= tx_pop;
      if (have && s_tx_ready) have <= 1'b0;
      if (pop_d) begin s_tx_data <= tx_dout; have <= 1'b1; end
      if (!have && !tx_pop && !pop_d && !tx_empty) tx_pop <= 1'b1;
    end
  end
endmodule
