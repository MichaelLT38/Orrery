// Power-up from a modelled SPI flash: the boot loader reads the model image, runs the stored
// test images and counts the results; the link then works with the loaded model.
//
// The flash holds a small two-layer network (40 -> 16 -> 10), its program and three test images.
// The third carries a wrong expected result on purpose, so the self test must report 2 of 3.
// Three more boot loaders, without a core behind them, start from images that must be refused:
// a wrong magic, another major version of the contract, and a model that needs wider
// accumulators than the bitstream has. They must report "no usable model" and write nothing.
`timescale 1ns/1ps
module tb_boot;
  import orrery_pkg::*;

  // ---------------- the good image ----------------
  wire sck, mosi, cs_n, flash_do;
  core_bench #(.HAS_BOOT(1), .BOOT_WAIT(50)) b (
    .boot_spi_sck (sck), .boot_spi_mosi (mosi), .boot_spi_cs_n (cs_n), .boot_spi_miso (cs_n ? 1'b1 : flash_do));
  spiflash_model u_flash (.sck, .cs_n, .mosi, .miso (flash_do));

  a_link_quiet_during_boot: assert property (@(posedge b.clk) disable iff (!b.rst_n)
    !b.boot_done |-> !b.miso_oe) else $error("the link drove MISO during boot");

  // ---------------- three images that must be refused ----------------
  for (genvar k = 0; k < 3; k++) begin : g_bad
    wire        f_sck, f_mosi, f_cs_n, f_do, m_req, done;
    wire [1:0]  status;
    int         writes = 0;
    boot_unit #(.WAIT_CYCLES(50), .ACC_BITS(32)) u (
      .clk (b.clk), .rst_n (b.rst_n),
      .spi_active (), .spi_sck (f_sck), .spi_mosi (f_mosi), .spi_cs_n (f_cs_n), .spi_miso (f_cs_n ? 1'b1 : f_do),
      .m_req, .m_we (), .m_region (), .m_addr (), .m_wdata (),
      .run_start (), .run_done (1'b0), .run_result ('0),
      .done, .status, .n_pass (), .n_total ());
    spiflash_model flash (.sck (f_sck), .cs_n (f_cs_n), .mosi (f_mosi), .miso (f_do));
    always @(posedge b.clk) if (m_req) writes++;
  end

  // ---------------- reference model ----------------
  byte signed W [int][8];
  int         P [256];
  function automatic int classify(byte signed x[$]);
    byte signed h [16], z [16];
    int best = 0;
    for (int g = 0; g < 2; g++) for (int L = 0; L < 8; L++) begin
      longint sum = P[8 * g + L], y;
      for (int i = 0; i < 40; i++) sum += longint'(W[g * 40 + i][L]) * longint'(x[i]);
      y = sum >>> 6; if (y > 127) y = 127; else if (y < -128) y = -128; if (y < 0) y = 0;
      h[8 * g + L] = 8'(y);
    end
    for (int g = 0; g < 2; g++) for (int L = 0; L < 8; L++) begin
      longint sum = P[64 + 8 * g + L], y;
      for (int i = 0; i < 16; i++) sum += longint'(W[200 + g * 16 + i][L]) * longint'(h[i]);
      y = sum >>> 5; if (y > 127) y = 127; else if (y < -128) y = -128;
      z[8 * g + L] = 8'(y);
    end
    for (int i = 1; i < 10; i++) if (z[i] > z[best]) best = i;
    return best;
  endfunction

  byte unsigned blob[$];
  function automatic void push_le(int v, int n);
    for (int k = 0; k < n; k++) blob.push_back(8'(v >> (8 * k)));
  endfunction

  initial begin
    byte unsigned wbytes[$], pbytes[$], prog[$], back[$], d[$];
    byte signed   timg[3][$], img[$];
    int           texp[3], want;
    automatic op_matvec_t l1 = '0, l2 = '0;
    automatic op_argmax_t am = '0;
    logic [31:0]  v, cyc;
    reg_caps_t    caps;
    reg_status_t  status;
    reg_selftest_t st;

    // weights: rows 0..79 (layer 1) and 200..231 (layer 2), zero between them
    for (int r = 0; r < 232; r++) for (int L = 0; L < 8; L++) begin
      W[r][L] = (r < 80 || r >= 200) ? 8'($urandom_range(0, 80) - 40) : 8'sd0;
      wbytes.push_back(W[r][L]);
    end
    for (int k = 0; k < 256; k++) begin
      P[k] = (k < 16 || (k >= 64 && k < 80)) ? $urandom_range(0, 4000) - 2000 : 0;
      for (int n = 0; n < 4; n++) pbytes.push_back(8'(P[k] >> (8 * n)));
    end
    l1.src = 1; l1.dst = 2; l1.relu = 1; l1.shift = 6; l1.n_in = 40; l1.w_row = 0;   l1.n_groups = 2; l1.param_base = 0;
    l2.src = 2; l2.dst = 1;              l2.shift = 5; l2.n_in = 16; l2.w_row = 200; l2.n_groups = 2; l2.param_base = 64;
    am.src = 1; am.length = 10;
    b.push_ins(prog, OP_MATVEC, l1);  b.push_ins(prog, OP_MATVEC, l2);  b.push_ins(prog, OP_ARGMAX, am);  b.push_ins(prog, OP_HALT, '0);
    for (int t = 0; t < 3; t++) begin
      repeat (40) timg[t].push_back(8'($urandom_range(0, 127)));
      texp[t] = classify(timg[t]);
    end

    // the flash image: header, weights, parameters, program, test records
    blob = {};
    push_le(FLASH_MAGIC, 4);
    blob.push_back(VERSION_MINOR); blob.push_back(VERSION_MAJOR);
    blob.push_back(8'd20);                                    // acc_bits this model needs
    blob.push_back(8'd0);
    push_le(wbytes.size(), 4); push_le(pbytes.size(), 4); push_le(prog.size(), 4);
    push_le(3, 4);                                            // test records
    push_le(40, 4);                                           // bytes per test image
    push_le(0, 4);
    foreach (wbytes[i]) blob.push_back(wbytes[i]);
    foreach (pbytes[i]) blob.push_back(pbytes[i]);
    foreach (prog[i])   blob.push_back(prog[i]);
    for (int t = 0; t < 3; t++) begin
      for (int k = 0; k < timg[t].size(); k++) blob.push_back(8'(timg[t][k]));
      blob.push_back(t == 2 ? 8'((texp[t] + 1) % 10) : 8'(texp[t]));     // the third is stored wrong
    end
    foreach (blob[i]) begin
      u_flash.mem[FLASH_BASE + i]        = blob[i];
      g_bad[0].flash.mem[FLASH_BASE + i] = (i == 0) ? 8'h58 : blob[i];                       // magic "XRRM"
      g_bad[1].flash.mem[FLASH_BASE + i] = (i == FLASH_HDR_VERSION + 1) ? 8'(VERSION_MAJOR + 1) : blob[i];
      g_bad[2].flash.mem[FLASH_BASE + i] = (i == FLASH_HDR_ACC_BITS) ? 8'd33 : blob[i];      // more than the 32 bits of mac_acc
    end
    $display("  flash image: %0d bytes; expected results %0d %0d %0d (the last stored wrong)", blob.size(), texp[0], texp[1], texp[2]);

    // ---------------- power up ----------------
    wait (b.boot_done);
    $display("  boot done at %0t: status %0d, self test %0d of %0d", $time, b.boot_status, b.boot_pass, b.boot_total);
    if (b.boot_status !== 2'd1 || b.boot_pass !== 12'd2 || b.boot_total !== 12'd3) begin
      b.errors++; $error("boot result: status %0d, %0d of %0d; expected status 1, 2 of 3", b.boot_status, b.boot_pass, b.boot_total);
    end
    repeat (10) @(posedge b.clk);

    // ---------------- the link after boot ----------------
    b.read_reg(REG_CAPS, v); caps = v;
    if (!caps.boot) begin b.errors++; $error("CAPS = 0x%08h: the boot flag is not set", v); end
    b.read_reg(REG_STATUS, v); status = v;
    if (status.boot != 1) begin b.errors++; $error("STATUS.boot = %0d, expected 1", status.boot); end
    b.read_reg(REG_SELFTEST, v); st = v;
    if (st.passed != 2 || st.total != 3) begin b.errors++; $error("SELFTEST = %0d of %0d, expected 2 of 3", st.passed, st.total); end

    // the model is in the memories
    b.read(REGION_WEIGHTS, 0, 64, back);
    for (int i = 0; i < 64; i++) if (back[i] !== wbytes[i]) begin b.errors++; $error("weights from flash: byte %0d differs", i); break; end
    b.read(REGION_PROGRAM, 0, prog.size(), back);
    if (back != prog) begin b.errors++; $error("program from flash differs"); end

    // a new input runs without the PC having loaded anything
    repeat (40) img.push_back(8'($urandom_range(0, 127)));
    want = classify(img);
    foreach (img[i]) d.push_back(8'(img[i]));
    b.write(REGION_ACT_A, 0, d);
    b.run(0, 0, 500, v, cyc);
    if (v !== want) begin b.errors++; $error("RUN after boot: %0d, expected %0d", v, want); end
    else $display("  RUN after boot, model from flash: digit %0d as expected", v);

    b.read_reg(REG_RUNS, v);
    if (v !== 32'd4) begin b.errors++; $error("RUNS = %0d, expected 4 (three self tests and one from the PC)", v); end
    b.read_reg(REG_ENG_ISSUE, v);
    if (v !== 4 * (2 * 40 + 2 * 16)) begin b.errors++; $error("ENG_ISSUE = %0d, expected %0d", v, 4 * (2 * 40 + 2 * 16)); end

    // ---------------- the three refused images ----------------
    wait (g_bad[0].done && g_bad[1].done && g_bad[2].done);
    if (g_bad[0].status !== 2'd2 || g_bad[0].writes != 0) begin b.errors++; $error("wrong magic: status %0d, %0d bytes written; expected status 2 and none", g_bad[0].status, g_bad[0].writes); end
    if (g_bad[1].status !== 2'd2 || g_bad[1].writes != 0) begin b.errors++; $error("another major version: status %0d, %0d bytes written", g_bad[1].status, g_bad[1].writes); end
    if (g_bad[2].status !== 2'd2 || g_bad[2].writes != 0) begin b.errors++; $error("model needing 33-bit accumulators: status %0d, %0d bytes written", g_bad[2].status, g_bad[2].writes); end
    $display("  three unusable images refused");

    if (b.errors == 0) $display("TB_BOOT PASS");
    else               $display("TB_BOOT FAIL (%0d errors)", b.errors);
    $finish;
  end

  initial begin
    #2s;
    $display("TB_BOOT FAIL (timeout)");
    $finish;
  end
endmodule
