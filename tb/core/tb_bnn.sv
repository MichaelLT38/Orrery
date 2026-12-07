// The exported binarized network (model/bnn) on the configuration of the `npu_bnn` bitstream,
// with real MNIST test images, against the values the exporter wrote (model/bnn/golden): the
// digit, the 256 hidden bits in bit buffer 1 and the ten scores in the trace memory.
// Where the model sits in the memories comes from its manifest.
// +IMAGES=n sets how many images are run (default 4).
`timescale 1ns/1ps
module tb_bnn;
  import orrery_pkg::*;

  wire b_sck, b_mosi, b_cs_n;
  core_bench #(.HAS_MATVEC(0), .HAS_BNN(1)) b (
    .boot_spi_sck (b_sck), .boot_spi_mosi (b_mosi), .boot_spi_cs_n (b_cs_n), .boot_spi_miso (1'b1));

  initial begin
    string root, mnist, model, man, hidden;
    automatic int images = 4;
    int fi, fp, fh, fs, n, bad, rows1, n_hidden, n_out, pc, pred, v, w[$];
    byte unsigned hdr[16], px[784], d[$], back[$];
    logic [31:0] res, cyc;
    reg_caps_t caps;

    void'($value$plusargs("ORRERY_ROOT=%s", root));
    void'($value$plusargs("MNIST=%s", mnist));
    void'($value$plusargs("IMAGES=%d", images));
    model = {root, "/model/bnn"};
    man   = {model, "/manifest.txt"};
    rows1 = b.manifest(man, "rows1"); n_hidden = b.manifest(man, "n_hidden"); n_out = b.manifest(man, "n_out"); pc = b.manifest(man, "pc");

    fi = $fopen({mnist, "/t10k-images-idx3-ubyte"}, "rb");
    fp = $fopen({model, "/golden/pred_all.txt"}, "r");
    fh = $fopen({model, "/golden/hidden.txt"}, "r");
    fs = $fopen({model, "/golden/scores.txt"}, "r");
    if (!fi || !fp || !fh || !fs) begin $display("TB_BNN FAIL (model or MNIST files missing)"); $finish; end
    void'($fread(hdr, fi));

    wait (b.rst_n);
    repeat (5) @(posedge b.clk);
    b.read_reg(REG_CAPS, res); caps = res;
    if (!caps.bnn || caps.matvec || caps.conv) begin b.errors++; $error("CAPS = 0x%08h does not describe this build", res); end
    b.write_file(REGION_WEIGHTS, 8 * b.manifest(man, "w_base"), {model, "/weights.bin"}, n);
    b.write_file(REGION_PARAMS,  4 * b.manifest(man, "thr_base1"), {model, "/thresholds.bin"}, n);
    b.write_file(REGION_PROGRAM, 16 * pc, {model, "/program.bin"}, n);

    for (int i = 0; i < images; i++) begin
      // the image as bits, 64 per row: 1 where the pixel is 128 or more, and 1 in the unused places
      void'($fread(px, fi));
      d = {};
      for (int k = 0; k < 8 * rows1; k++) begin
        automatic byte unsigned bits = 8'hFF;
        for (int j = 0; j < 8; j++) if (8 * k + j < 784 && px[8 * k + j] < 128) bits[j] = 1'b0;
        d.push_back(bits);
      end
      void'($fscanf(fp, "%d\n", pred));
      b.write(REGION_BITS, 0, d);
      b.run(pc, 0, 4000, res, cyc);
      if (res !== pred) begin b.errors++; $error("image %0d: digit %0d, expected %0d", i, res, pred); end
      bad = 0;
      void'($fscanf(fh, "%s\n", hidden));
      b.read(REGION_BITS, 128, n_hidden / 8, back);              // bit buffer 1
      for (int k = 0; k < n_hidden; k++) if (back[k / 8][k % 8] !== (hidden[k] == "1")) bad++;
      b.read_words(REGION_TRACE, 0, n_out, w);
      for (int k = 0; k < n_out; k++) begin void'($fscanf(fs, "%d", v)); if (w[k] !== v) bad++; end
      if (bad) begin b.errors++; $error("image %0d: %0d hidden bits or scores differ from the exported ones", i, bad); end
      else $display("  image %0d: digit %0d, %0d hidden bits and %0d scores as exported, %0d clocks", i, res, n_hidden, n_out, cyc);
    end

    // this bitstream has no MATVEC engine: its opcode ends a program with an error code
    begin
      automatic byte unsigned prog[$];
      b.push_ins(prog, OP_MATVEC, '0);
      b.write(REGION_PROGRAM, 0, prog);
      b.run(0, 0, 100, res, cyc);
      if (res !== RESULT_BAD_OPCODE) begin b.errors++; $error("MATVEC without that engine: RESULT 0x%08h", res); end
    end

    if (b.errors == 0) $display("TB_BNN PASS");
    else               $display("TB_BNN FAIL (%0d errors)", b.errors);
    $finish;
  end

  initial begin
    #5s;
    $display("TB_BNN FAIL (timeout)");
    $finish;
  end
endmodule
