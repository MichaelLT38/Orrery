// The exported INT8 network (model/mlp) on the configuration of the `npu` bitstream, with real
// MNIST test images, against the values the exporter wrote (model/mlp/golden):
//   one image per program    digit, hidden layer, logits, and the sums in the trace memory
//   two images per program   dual 8x8 mode: both digits and both hidden layers
//   16-bit accumulators      the acc16 flag: both digits
//   streaming                images go to the two staging banks while programs run and wait
// +PAIRS=n sets how many pairs of images are run (default 3).
`timescale 1ns/1ps
module tb_mlp;
  import orrery_pkg::*;

  wire b_sck, b_mosi, b_cs_n;
  core_bench #(.HAS_MATVEC(1), .HAS_DUAL(1), .HAS_STAGE(1)) b (
    .boot_spi_sck (b_sck), .boot_spi_mosi (b_mosi), .boot_spi_cs_n (b_cs_n), .boot_spi_miso (1'b1));

  string root, mnist, model;
  int    n_img = 6;
  byte unsigned xq [$][784];          // pixel >> 1
  int pred [10000], pred16 [10000];
  int l1_out [$][64], l1_acc [$][64], l2_out [$][10], l2_acc [$][10];

  task automatic image(int i, output byte unsigned d[$]);
    d = {};
    for (int k = 0; k < 784; k++) d.push_back(xq[i][k]);
  endtask
  task automatic compare(string what, int img, byte unsigned got[$], int want[], int n);
    for (int k = 0; k < n; k++) if (got[k] !== 8'(want[k])) begin
      b.errors++; $error("image %0d, %s[%0d] = %0d, expected %0d", img, what, k, $signed(got[k]), want[k]); return;
    end
  endtask

  initial begin
    automatic int pairs = 3;
    int fi, fd, n;
    byte unsigned hdr[16], px[784], d[$], back[$], s[$], rx[$], none[$], rcmd, body[$];
    logic [31:0] res, cyc, cyc_single;
    int w[$], p;
    bit crc_ok;

    void'($value$plusargs("ORRERY_ROOT=%s", root));
    void'($value$plusargs("MNIST=%s", mnist));
    void'($value$plusargs("PAIRS=%d", pairs));
    n_img = 2 * pairs;
    model = {root, "/model/mlp"};

    // ---------------- files ----------------
    fi = $fopen({mnist, "/t10k-images-idx3-ubyte"}, "rb");
    if (!fi) begin $display("TB_MLP FAIL (no MNIST test images under %s)", mnist); $finish; end
    void'($fread(hdr, fi));
    for (int i = 0; i < n_img; i++) begin
      void'($fread(px, fi));
      foreach (px[k]) px[k] = px[k] >> 1;
      xq.push_back(px);
    end
    $fclose(fi);
    fd = $fopen({model, "/golden/pred_all.txt"}, "r");       foreach (pred[i])   void'($fscanf(fd, "%d\n", pred[i]));   $fclose(fd);
    fd = $fopen({model, "/golden/pred_acc16_all.txt"}, "r"); foreach (pred16[i]) void'($fscanf(fd, "%d\n", pred16[i])); $fclose(fd);
    begin
      automatic int f1 = $fopen({model, "/golden/l1_out.txt"}, "r"), f2 = $fopen({model, "/golden/l1_acc.txt"}, "r");
      automatic int f3 = $fopen({model, "/golden/l2_out.txt"}, "r"), f4 = $fopen({model, "/golden/l2_acc.txt"}, "r");
      if (!f1 || !f2 || !f3 || !f4) begin $display("TB_MLP FAIL (golden files missing under %s)", model); $finish; end
      for (int i = 0; i < n_img; i++) begin
        int a[64], c[64], e[10], g[10];
        for (int k = 0; k < 64; k++) begin void'($fscanf(f1, "%d", a[k])); void'($fscanf(f2, "%d", c[k])); end
        for (int k = 0; k < 10; k++) begin void'($fscanf(f3, "%d", e[k])); void'($fscanf(f4, "%d", g[k])); end
        l1_out.push_back(a); l1_acc.push_back(c); l2_out.push_back(e); l2_acc.push_back(g);
      end
    end

    wait (b.rst_n);
    repeat (5) @(posedge b.clk);

    // ---------------- the model ----------------
    b.write_file(REGION_WEIGHTS, 0, {model, "/weights.bin"}, n);
    b.write_file(REGION_PARAMS,  0, {model, "/params.bin"}, n);
    b.write_file(REGION_PROGRAM, 0, {model, "/program.bin"}, n);
    if (n != 448) begin b.errors++; $error("program.bin has %0d bytes, expected 448 (run sw/lua/quantize_mlp.lua)", n); end

    // ---------------- one image per program (pc 0) ----------------
    for (int i = 0; i < 2; i++) begin
      image(i, d); b.write(REGION_ACT_A, 0, d);
      b.run(0, 0, 8000, res, cyc); cyc_single = cyc;
      if (res !== pred[i]) begin b.errors++; $error("image %0d: digit %0d, expected %0d", i, res, pred[i]); end
      b.read(REGION_ACT_B, 0, 64, back);   compare("hidden", i, back, l1_out[i], 64);
      b.read(REGION_ACT_A, 0, 10, back);   compare("logits", i, back, l2_out[i], 10);
      // after the program the trace holds the sums of layer 2 at 0..9 and of layer 1 from 16 on
      b.read_words(REGION_TRACE, 0, 64, w);
      for (int k = 0; k < 10; k++)  if (w[k] !== l2_acc[i][k]) begin b.errors++; $error("image %0d: layer 2 sum %0d = %0d, expected %0d", i, k, w[k], l2_acc[i][k]); break; end
      for (int k = 16; k < 64; k++) if (w[k] !== l1_acc[i][k]) begin b.errors++; $error("image %0d: layer 1 sum %0d = %0d, expected %0d", i, k, w[k], l1_acc[i][k]); break; end
      $display("  image %0d: digit %0d, every layer value as exported, %0d clocks", i, res, cyc);
    end

    // ---------------- two images per program (pc 8), and with 16-bit accumulators (pc 16) ----------------
    for (int pr = 0; pr < pairs; pr++) begin
      automatic int i = 2 * pr, j = 2 * pr + 1;
      for (int acc16 = 0; acc16 < 2; acc16++) begin
        image(i, d); b.write(REGION_ACT_A, 0, d);
        image(j, d); b.write(REGION_ACT_B, 0, d);
        b.run(acc16 ? 16 : 8, 0, 8000, res, cyc);
        if (res !== (acc16 ? {16'(pred16[i]), 16'(pred16[j])} : {16'(pred[i]), 16'(pred[j])})) begin
          b.errors++; $error("%s, images %0d and %0d: RESULT 0x%08h, expected digits %0d and %0d", acc16 ? "acc16" : "dual", i, j, res,
                             acc16 ? pred16[i] : pred[i], acc16 ? pred16[j] : pred[j]);
        end
        if (!acc16) begin
          b.read(REGION_ACT_A, 1024, 64, back); compare("dual hidden, image 1", i, back, l1_out[i], 64);
          b.read(REGION_ACT_B, 1024, 64, back); compare("dual hidden, image 2", j, back, l1_out[j], 64);
          $display("  images %0d and %0d in one pass: digits %0d and %0d, %0d clocks for both (%.2f times one image)",
                   i, j, res >> 16, res & 16'hFFFF, cyc, real'(cyc) / real'(cyc_single));
        end else
          $display("  images %0d and %0d with 16-bit accumulators: digits %0d and %0d, as exported", i, j, res >> 16, res & 16'hFFFF);
      end
    end

    // ---------------- streaming (pc 24) ----------------
    // One transfer: image k goes to staging bank k % 2 and a RUN on that bank follows at once.
    // The image travels while the previous program runs; a RUN waits if it arrives early.
    s = {};
    for (int i = 0; i < n_img; i++) begin
      image(i, d);
      for (int o = 0; o < 784; o += 252) begin
        automatic byte unsigned part[$];
        for (int k = o; k < 784 && k < o + 252; k++) part.push_back(d[k]);
        b.build_write(b.addr_of(REGION_STAGE, 1024 * (i % 2) + o), part, s);
      end
      b.frame(CMD_RUN, '{8'd24, 8'(i % 2)}, 0, s);
    end
    repeat (8000 / 60 + 20) s.push_back(8'h00);
    b.spi_xfer(s, rx); p = 0; n = 0;
    while (b.parse(rx, p, rcmd, body, crc_ok)) begin
      if (!crc_ok) begin b.errors++; $error("streaming: a reply with a wrong CRC"); end
      else if (rcmd == CMD_RUN) begin
        if (b.le32(body, 0) !== pred[n]) begin b.errors++; $error("streaming, image %0d: digit %0d, expected %0d", n, b.le32(body, 0), pred[n]); end
        n++;
      end else if (rcmd != CMD_WRITE) begin b.errors++; $error("streaming: unexpected reply 0x%02h", rcmd); end
    end
    if (n != n_img) begin b.errors++; $error("streaming: %0d RUN replies for %0d images", n, n_img); end
    else $display("  streaming: %0d images, digits as exported", n_img);

    if (b.err_cnt != 0) begin b.errors++; $error("%0d frames were refused", b.err_cnt); end
    if (b.errors == 0) $display("TB_MLP PASS");
    else               $display("TB_MLP FAIL (%0d errors)", b.errors);
    $finish;
  end

  initial begin
    #5s;
    $display("TB_MLP FAIL (timeout)");
    $finish;
  end
endmodule
