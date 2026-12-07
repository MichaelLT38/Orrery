// The `lutnet` bitstream driven only through its pins, as the PC drives the board. The same file
// runs on the RTL (tools/regress.lua) and on the placed and routed netlist with its delays
// (luajit tools/sim_post.lua lutnet).
//
// MNIST test images go in, and the digit must be the one the Lua model predicts
// (golden/pred_all.txt). The ten scores in TRACE must agree with the digit. The registers must
// describe the bitstream, and a read of a memory it does not have and a frame with a wrong CRC
// must be answered as the contract says.
// +MODEL=<dir> selects the exported model (default <repo>/model/lutnet_local, the one that is built).
`timescale 1ns/1ps
module tb_post_lutnet;
  import orrery_pkg::*;
  import lutnet_in_pkg::*;

  logic sck = 1'b0, mosi = 1'b0;
  wire  sck_w = sck, mosi_w = mosi;
  wire  miso_w;
  pullup (miso_w);                     // the FT232H input has a pull-up
  lutnet_top dut (.sck (sck_w), .mosi (mosi_w), .miso (miso_w), .led_r (), .led_g (), .led_b ());
  wire miso_line = miso_w;

  `include "spi_host.svh"
  `include "post_link.svh"

  initial begin
    automatic string root = ".", mnist = "datasets/mnist", model = "";
    automatic int NIMG = 12, agree = 0;
    int fi, fp, p;
    byte unsigned hdr[16], img[784];
    int pred [];
    byte unsigned s[$], rx[$], back[$];
    logic [31:0] res, cyc;
    reg_caps_t caps;

    void'($value$plusargs("ORRERY_ROOT=%s", root));
    void'($value$plusargs("MNIST=%s", mnist));
    model = {root, "/model/lutnet_local"};
    void'($value$plusargs("MODEL=%s", model));
    fi = $fopen({mnist, "/t10k-images-idx3-ubyte"}, "rb");
    fp = $fopen({model, "/golden/pred_all.txt"}, "r");
    if (fi == 0 || fp == 0) begin $display("TB_POST_LUTNET FAIL (cannot open the data files)"); $finish; end
    void'($fread(hdr, fi));
    pred = new[NIMG];
    foreach (pred[i]) void'($fscanf(fp, "%d\n", pred[i]));

    // the netlist needs its power-on reset and the oscillator's first clocks
    #200us;

    // ---------------- registers ----------------
    read(REGION_REGS, 4 * REG_ID, 12, back);
    caps = le32(back, 8);
    if (le32(back, 0) !== REG_ID_VALUE || !caps.lutnet || caps.matvec || caps.bnn || caps.conv) begin
      errors++; $error("ID 0x%08h, CAPS 0x%08h do not describe lutnet", le32(back, 0), le32(back, 8));
    end

    // ---------------- images ----------------
    for (int i = 0; i < NIMG; i++) begin
      automatic byte unsigned bits[$] = {};
      automatic int best = 0;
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
      write(REGION_BITS, 0, bits);
      run(0, 16, res, cyc);
      if (res === pred[i]) agree++;
      else begin errors++; $error("image %0d: digit %0d, the Lua model says %0d", i, res, pred[i]); end
      // the scores: the digit is the first largest one
      read(REGION_TRACE, 0, 40, back);
      for (int k = 1; k < 10; k++) if (le32(back, 4 * k) > le32(back, 4 * best)) best = k;
      if (best !== res) begin errors++; $error("image %0d: the scores in TRACE give digit %0d, RESULT says %0d", i, best, res); end
      if (i == 0) power_run(0, 64);                           // the network takes 8 clocks; the link's byte is the unit here
    end
    $display("  %0d of %0d MNIST test images: the same digit as the Lua model", agree, NIMG);

    // ---------------- what must be refused ----------------
    s = {}; build_read(addr_of(REGION_WEIGHTS, 0), 8, s); spi_xfer(s, rx); p = 0;
    expect_err("READ of the weight memory", rx, p, ERR_ADDRESS);
    s = {}; build_read(addr_of(REGION_TRACE, 0), 4, s); s[5] ^= 8'h40; spi_xfer(s, rx); p = 0;
    expect_err("READ with a wrong CRC", rx, p, ERR_CRC);

    if (errors == 0) $display("TB_POST_LUTNET PASS");
    else             $display("TB_POST_LUTNET FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #500ms;
    $display("TB_POST_LUTNET FAIL (timeout)");
    $finish;
  end
endmodule
