// Host link: SPI PHY, reply FIFO and framer. The interface to the rest of the chip is a
// byte-wide memory port, the controls of the sequencer, and counters for the registers.
module link_core
  import orrery_pkg::*;
#(
  parameter logic [15:0] REGIONS  = REGIONS_DEFINED,    // the regions this bitstream contains,
  parameter logic [15:0] READABLE = REGIONS_READABLE,   // those of them the PC may read
  parameter logic [15:0] WRITABLE = REGIONS_WRITABLE,   // and write
  parameter bit          STREAM   = 1'b0                // 1: a byte stream (stream_phy) in place of SPI
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        sck,
  input  logic        mosi,
  output logic        miso,
  output logic        miso_oe,
  // the byte stream, with STREAM
  input  logic [7:0]  s_rx_data,
  input  logic        s_rx_valid,
  output logic        s_rx_ready,
  output logic [7:0]  s_tx_data,
  output logic        s_tx_valid,
  input  logic        s_tx_ready,
  // memory host port: {region, offset}; a read returns its byte two clocks after mem_req
  output logic        mem_req,
  output logic        mem_we,
  output logic [20:0] mem_addr,
  output logic [7:0]  mem_wdata,
  input  logic [7:0]  mem_rdata,
  // programs
  output logic        run_start,
  output logic [4:0]  run_pc,
  output logic        run_bank,
  input  logic        run_done,
  input  logic [63:0] run_reply,       // {CYCLES, RESULT}
  output logic        outstanding,
  output logic        queued,
  // for the registers
  output logic [15:0] frame_cnt,
  output logic [15:0] err_cnt,
  output err_e        last_error,
  output logic        rx_strobe,       // one link byte received
  output logic        tx_strobe        // one reply byte taken by the PHY
);
  logic       hunt, rx_open, sync_found, rx_valid;
  logic [7:0] rx_byte;
  logic       push, pop, empty, full, room;
  logic [7:0] push_data, dout;

  assign rx_strobe = rx_valid;
  assign tx_strobe = pop;

  if (STREAM) begin : g_stream
    stream_phy u_phy (
      .clk, .rst_n,
      .s_rx_data, .s_rx_valid, .s_rx_ready, .s_tx_data, .s_tx_valid, .s_tx_ready,
      .hunt, .rx_open, .sync_found, .rx_valid, .rx_byte,
      .tx_empty  (empty),
      .tx_room   (room),
      .tx_dout   (dout),
      .tx_pop    (pop)
    );
    assign miso = 1'b1; assign miso_oe = 1'b0;
  end else begin : g_spi
    spi_phy u_phy (
      .clk, .rst_n,
      .sck_pin   (sck),
      .mosi_pin  (mosi),
      .miso, .miso_oe,
      .hunt, .sync_found, .rx_valid, .rx_byte,
      .tx_empty  (empty),
      .tx_dout   (dout),
      .tx_pop    (pop)
    );
    assign s_rx_ready = 1'b0; assign s_tx_data = '0; assign s_tx_valid = 1'b0;
  end

  // `room`: a whole RUN reply (12 bytes) fits. On a byte stream, a whole reply of any kind
  // (at most 259 bytes) fits: the framer drops the header and CRC bytes of a reply that meets a
  // full queue, and on SPI the PC's filler keeps the queue from filling, which a stream does not.
  // stream_phy takes a byte only while `room` is high.
  fifo_sync #(.W(8), .DEPTH(512), .ROOM(STREAM ? 260 : 12)) u_txq (
    .clk, .rst_n,
    .push, .din (push_data),
    .pop,  .dout,
    .empty, .full, .room
  );

  link_framer #(.REGIONS(REGIONS), .READABLE(READABLE), .WRITABLE(WRITABLE)) u_framer (
    .clk, .rst_n,
    .sync_found, .rx_valid, .rx_byte, .hunt, .rx_open,
    .push, .push_data, .full, .room,
    .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_rdata,
    .run_start, .run_pc, .run_bank, .run_done, .run_reply, .outstanding, .queued,
    .frame_cnt, .err_cnt, .last_error
  );
endmodule
