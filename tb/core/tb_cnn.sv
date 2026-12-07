// The exported CNN (model/cnn) on the configuration of the `npu_cnn` bitstream, with real MNIST
// test images, against the values the exporter wrote (model/cnn/golden): the digit, the pooled
// feature map that the conv engine leaves in buffer B, and the logits.
// +IMAGES=n sets how many images are run (default 2).
`timescale 1ns/1ps
module tb_cnn;
  import orrery_pkg::*;

  wire b_sck, b_mosi, b_cs_n;
  core_bench #(.HAS_MATVEC(1), .HAS_CONV(1)) b (
    .boot_spi_sck (b_sck), .boot_spi_mosi (b_mosi), .boot_spi_cs_n (b_cs_n), .boot_spi_miso (1'b1));

  initial begin
    string root, mnist, model;
    automatic int images = 2;
    int fi, fp, fpool, flog, n, n_pooled, bad;
    byte unsigned hdr[16], px[784], d[$], back[$];
    int pred, v;
    logic [31:0] res, cyc;

    void'($value$plusargs("ORRERY_ROOT=%s", root));
    void'($value$plusargs("MNIST=%s", mnist));
    void'($value$plusargs("IMAGES=%d", images));
    model = {root, "/model/cnn"};
    n_pooled = b.manifest({model, "/manifest.txt"}, "pooled");

    fi    = $fopen({mnist, "/t10k-images-idx3-ubyte"}, "rb");
    fp    = $fopen({model, "/golden/pred_all.txt"}, "r");
    fpool = $fopen({model, "/golden/pooled.txt"}, "r");
    flog  = $fopen({model, "/golden/logits.txt"}, "r");
    if (!fi || !fp || !fpool || !flog) begin $display("TB_CNN FAIL (model or MNIST files missing)"); $finish; end
    void'($fread(hdr, fi));

    wait (b.rst_n);
    repeat (5) @(posedge b.clk);
    b.write_file(REGION_WEIGHTS, 0, {model, "/weights.bin"}, n);
    b.write_file(REGION_PARAMS,  0, {model, "/params.bin"}, n);
    b.write_file(REGION_PROGRAM, 0, {model, "/program.bin"}, n);

    for (int i = 0; i < images; i++) begin
      void'($fread(px, fi));
      d = {};
      foreach (px[k]) d.push_back(px[k] >> 1);
      void'($fscanf(fp, "%d\n", pred));
      b.write(REGION_ACT_A, 0, d);
      b.run(0, 0, 10500, res, cyc);
      if (res !== pred) begin b.errors++; $error("image %0d: digit %0d, expected %0d", i, res, pred); end
      bad = 0;
      b.read(REGION_ACT_B, 0, n_pooled, back);
      for (int k = 0; k < n_pooled; k++) begin void'($fscanf(fpool, "%d", v)); if (back[k] !== 8'(v)) bad++; end
      b.read(REGION_ACT_A, 0, 10, back);
      for (int k = 0; k < 10; k++) begin void'($fscanf(flog, "%d", v)); if (back[k] !== 8'(v)) bad++; end
      if (bad) begin b.errors++; $error("image %0d: %0d pooled or logit values differ from the exported ones", i, bad); end
      else $display("  image %0d: digit %0d, %0d pooled values and 10 logits as exported, %0d clocks", i, res, n_pooled, cyc);
    end

    if (b.err_cnt != 0) begin b.errors++; $error("%0d frames were refused", b.err_cnt); end
    if (b.errors == 0) $display("TB_CNN PASS");
    else               $display("TB_CNN FAIL (%0d errors)", b.errors);
    $finish;
  end

  initial begin
    #5s;
    $display("TB_CNN FAIL (timeout)");
    $finish;
  end
endmodule
