// The LUT network through the link, with real MNIST test images, against the predictions of the
// Lua model (golden/pred_all.txt). Also checked: the ten scores in TRACE agree with the digit,
// the registers describe the bitstream, and the link refuses what this bitstream does not have.
// +MODEL=<dir> selects the exported model (default <repo>/model/lutnet_local, the one that is built).
`timescale 1ns/1ps
module tb_lutnet;
  import orrery_pkg::*;
  import lutnet_in_pkg::*;

  logic clk = 1'b0, rst_n = 1'b0;
  logic sck = 1'b0, mosi = 1'b0;
  logic miso, miso_oe;
  logic [2:0]  led_color;
  logic [15:0] frame_cnt, err_cnt;
  logic [1:0]  led_state;

  always #20.833 clk = ~clk;

  logic [7:0] s_rx_data = '0, s_tx_data;                     // the byte stream of the Fomu: not used here
  logic       s_rx_valid = 1'b0, s_rx_ready, s_tx_valid, s_tx_ready = 1'b0, reboot;
  lutnet_core dut (.*);
  wire miso_line = miso_oe ? miso : 1'b1;

  `include "spi_host.svh"

  task automatic read_words(region_e region, int index, int n, output int w[$]);
    byte unsigned s[$], rx[$], rcmd, body[$];
    bit crc_ok;
    int p = 0;
    w = {};
    build_read(addr_of(region, 4 * index), 4 * n, s); spi_xfer(s, rx);
    if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_READ || !crc_ok) begin errors++; $error("READ of region %0d: no valid reply", region); return; end
    for (int k = 0; k < n; k++) w.push_back(int'(le32(body, 4 * k)));
  endtask

  initial begin
    automatic string root = ".", mnist = "datasets/mnist", model = "";
    automatic int NIMG = 30, agree = 0;
    int fi, fp, p, w[$];
    byte unsigned hdr[16], img[784];
    int pred [];
    byte unsigned s[$], rx[$], none[$], body[$], rcmd;
    bit crc_ok;
    reg_caps_t caps;

    void'($value$plusargs("ORRERY_ROOT=%s", root));
    void'($value$plusargs("MNIST=%s", mnist));
    model = {root, "/model/lutnet_local"};
    void'($value$plusargs("MODEL=%s", model));
    fi = $fopen({mnist, "/t10k-images-idx3-ubyte"}, "rb");
    fp = $fopen({model, "/golden/pred_all.txt"}, "r");
    if (fi == 0 || fp == 0) begin $display("TB_LUTNET FAIL (cannot open the data files)"); $finish; end
    void'($fread(hdr, fi));
    pred = new[NIMG];
    foreach (pred[i]) void'($fscanf(fp, "%d\n", pred[i]));

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);

    read_words(REGION_REGS, REG_ID, 3, w);
    caps = w[2];
    if (w[0] !== REG_ID_VALUE || w[1] !== {16'd0, VERSION_MAJOR, VERSION_MINOR} || !caps.lutnet || caps.matvec || caps.bnn || caps.conv) begin
      errors++; $error("ID 0x%08h, VERSION 0x%08h, CAPS 0x%08h do not describe this bitstream", w[0], w[1], w[2]);
    end

    for (int i = 0; i < NIMG; i++) begin
      automatic byte unsigned bits[$] = {};
      int got, best;
      void'($fread(img, fi));
      // the rectangle the network reads, row by row: 1 where the pixel is 128 or more
      for (int k = 0; k < IN_BITS / 8; k++) begin
        automatic byte unsigned v = 0;
        for (int j = 0; j < 8; j++) begin
          automatic int n = 8 * k + j, r = n / IN_COLS, c = n % IN_COLS;
          if (img[(IN_ROW0 + r) * 28 + IN_COL0 + c] >= 128) v[j] = 1'b1;
        end
        bits.push_back(v);
      end
      s = {}; build_write(addr_of(REGION_BITS, 0), bits, s); build_run(0, 0, 4, s);
      spi_xfer(s, rx); p = 0;
      expect_reply("image write", rx, p, CMD_WRITE, none);
      if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_RUN || !crc_ok) begin errors++; $error("image %0d: no valid RUN reply", i); continue; end
      got = le32(body, 0);
      if (got == pred[i]) agree++;
      else begin errors++; $error("image %0d: digit %0d, the Lua model says %0d", i, got, pred[i]); end
      // the scores: the digit is the first largest one
      read_words(REGION_TRACE, 0, 10, w);
      best = 0;
      for (int k = 1; k < 10; k++) if (w[k] > w[best]) best = k;
      if (best != got) begin errors++; $error("image %0d: the scores in TRACE give digit %0d, RESULT says %0d", i, best, got); end
    end
    $display("  %0d of %0d MNIST test images: the same digit as the Lua model", agree, NIMG);

    read_words(REGION_REGS, REG_RUNS, 1, w);
    if (w[0] !== NIMG) begin errors++; $error("RUNS = %0d after %0d programs", w[0], NIMG); end

    // not in this bitstream: the weight memory, and reading the input back
    s = {}; build_read(addr_of(REGION_WEIGHTS, 0), 8, s); spi_xfer(s, rx); p = 0;
    expect_err("READ of the weight memory", rx, p, ERR_ADDRESS);
    s = {}; build_read(addr_of(REGION_BITS, 0), 8, s); spi_xfer(s, rx); p = 0;
    expect_err("READ of the input bits", rx, p, ERR_ADDRESS);
    // the status light's idle colour
    s = {}; build_write(addr_of(REGION_REGS, 4 * REG_CONTROL), '{8'h06}, s); spi_xfer(s, rx); p = 0;
    expect_reply("WRITE CONTROL", rx, p, CMD_WRITE, none);
    if (led_color !== 3'd6) begin errors++; $error("led_color = %0d after CONTROL was written with 6", led_color); end

    if (errors == 0) $display("TB_LUTNET PASS");
    else             $display("TB_LUTNET FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #1s;
    $display("TB_LUTNET FAIL (timeout)");
    $finish;
  end
endmodule
