// The `npu` bitstream driven only through its pins, with a model of the board's SPI flash on the
// same four wires. The same file runs on the RTL (tools/regress.lua) and on the placed and
// routed netlist with its delays (luajit tools/sim_post.lua npu).
//
// Power-up: the FPGA reads a small two-layer network (40 -> 16 -> 10), its program and three test
// images from the flash and runs the self test. The third test image is stored with a wrong
// expected result, so the self test must report 2 of 3. The PC keeps its pins released until the
// flash has been deselected for a while, as the tools do on the board.
//
// Then, through the link: the registers and the loaded model; a run with a new image; a run from
// each bank of the input staging; one dual run with two images; a program with an illegal
// operand; a frame with a wrong CRC.
`timescale 1ns/1ps
module tb_post_npu;
  import orrery_pkg::*;

  logic sck = 1'b0, mosi = 1'b0;
  logic host_on = 1'b0;                    // the PC drives SCK and MOSI only after the boot
  wire  sck_w, mosi_w, miso_w, fcs_w, flash_do;
  assign sck_w  = host_on ? sck  : 1'bz;
  assign mosi_w = host_on ? mosi : 1'bz;
  assign miso_w = (fcs_w === 1'b0) ? flash_do : 1'bz;
  pullup (sck_w); pullup (mosi_w); pullup (miso_w);
  pullup (fcs_w);                          // R8 on the board keeps the flash deselected
  npu_top dut (.sck (sck_w), .mosi (mosi_w), .miso (miso_w), .fcs (fcs_w), .led_r (), .led_g (), .led_b ());
  spiflash_model u_flash (.sck (sck_w), .cs_n (fcs_w), .mosi (mosi_w), .miso (flash_do));
  wire miso_line = miso_w;

  `include "spi_host.svh"
  `include "post_link.svh"

  // ---------------- the network and its reference ----------------
  localparam int N_IN = 40, W_L2 = 200, P_L2 = 64, S1 = 6, S2 = 5;
  byte signed W [232][8];
  int         P [80];
  byte signed h [16], z [16];              // layer outputs of the last classify()
  function automatic int classify(byte signed x[$]);
    int best = 0;
    for (int g = 0; g < 2; g++) for (int L = 0; L < 8; L++) begin
      longint sum = P[8 * g + L], y;
      for (int i = 0; i < N_IN; i++) sum += longint'(W[g * N_IN + i][L]) * longint'(x[i]);
      y = sum >>> S1; if (y > 127) y = 127; else if (y < -128) y = -128; if (y < 0) y = 0;
      h[8 * g + L] = 8'(y);
    end
    for (int g = 0; g < 2; g++) for (int L = 0; L < 8; L++) begin
      longint sum = P[P_L2 + 8 * g + L], y;
      for (int i = 0; i < 16; i++) sum += longint'(W[W_L2 + g * 16 + i][L]) * longint'(h[i]);
      y = sum >>> S2; if (y > 127) y = 127; else if (y < -128) y = -128;
      z[8 * g + L] = 8'(y);
    end
    for (int i = 1; i < 10; i++) if (z[i] > z[best]) best = i;
    return best;
  endfunction
  function automatic void new_image(ref byte signed img[$], ref byte unsigned bytes[$]);
    img = {}; bytes = {};
    repeat (N_IN) begin img.push_back(8'($urandom_range(0, 127))); bytes.push_back(8'(img[$])); end
  endfunction

  byte unsigned blob[$];
  function automatic void push_le(int v, int n);
    for (int k = 0; k < n; k++) blob.push_back(8'(v >> (8 * k)));
  endfunction

  initial begin
    byte unsigned wbytes[$], pbytes[$], prog[$], back[$], d[$], s[$], rx[$];
    byte signed   timg[3][$], img[$], img2[$];
    byte signed   h1 [16], z1 [16];
    int           texp[3], want, quiet, p, wrong;
    automatic op_matvec_t l1 = '0, l2 = '0;
    op_matvec_t   v3;
    automatic op_argmax_t am = '0;
    logic [31:0]  res, cyc;
    reg_caps_t    caps;
    reg_status_t  status;
    reg_selftest_t st;

    // ---------------- the flash image ----------------
    // weights: rows 0..79 (layer 1) and 200..231 (layer 2), zero between them
    for (int r = 0; r < 232; r++) for (int L = 0; L < 8; L++) begin
      W[r][L] = (r < 80 || r >= W_L2) ? 8'($urandom_range(0, 80) - 40) : 8'sd0;
      wbytes.push_back(W[r][L]);
    end
    for (int k = 0; k < 80; k++) begin
      P[k] = (k < 16 || k >= P_L2) ? $urandom_range(0, 4000) - 2000 : 0;
      for (int n = 0; n < 4; n++) pbytes.push_back(8'(P[k] >> (8 * n)));
    end
    l1.src = 1; l1.dst = 2; l1.relu = 1; l1.shift = S1; l1.n_in = N_IN; l1.w_row = 0;    l1.n_groups = 2; l1.param_base = 0;
    l2.src = 2; l2.dst = 1;              l2.shift = S2; l2.n_in = 16;   l2.w_row = W_L2; l2.n_groups = 2; l2.param_base = P_L2;
    am.src = 1; am.length = 10;
    push_ins(prog, OP_MATVEC, l1); push_ins(prog, OP_MATVEC, l2); push_ins(prog, OP_ARGMAX, am); push_ins(prog, OP_HALT, '0);
    for (int t = 0; t < 3; t++) begin
      repeat (N_IN) timg[t].push_back(8'($urandom_range(0, 127)));
      texp[t] = classify(timg[t]);
    end
    push_le(FLASH_MAGIC, 4);
    blob.push_back(VERSION_MINOR); blob.push_back(VERSION_MAJOR);
    blob.push_back(8'd20);                                    // accumulator bits this model needs
    blob.push_back(8'd0);
    push_le(wbytes.size(), 4); push_le(pbytes.size(), 4); push_le(prog.size(), 4);
    push_le(3, 4);                                            // test records
    push_le(N_IN, 4);                                         // bytes per test image
    push_le(0, 4);
    foreach (wbytes[i]) blob.push_back(wbytes[i]);
    foreach (pbytes[i]) blob.push_back(pbytes[i]);
    foreach (prog[i])   blob.push_back(prog[i]);
    for (int t = 0; t < 3; t++) begin
      for (int k = 0; k < timg[t].size(); k++) blob.push_back(8'(timg[t][k]));
      blob.push_back(t == 2 ? 8'((texp[t] + 1) % 10) : 8'(texp[t]));     // the third is stored wrong
    end
    foreach (blob[i]) u_flash.mem[FLASH_BASE + i] = blob[i];

    // ---------------- power-up ----------------
    // The boot loader selects the flash, reads the image and runs the self test. The boot is over
    // when the flash has stayed deselected for 300 microseconds.
    wait (fcs_w === 1'b0);
    quiet = 0;
    while (quiet < 300) begin #1us; quiet = (fcs_w === 1'b0) ? 0 : quiet + 1; end
    $display("  boot over at %0t (flash image of %0d bytes)", $time, blob.size());
    host_on = 1'b1;
    #20us;

    // ---------------- registers and the loaded model ----------------
    read(REGION_REGS, 4 * REG_ID, 12, back);
    caps = le32(back, 8);
    if (le32(back, 0) !== REG_ID_VALUE || !caps.matvec || !caps.dual || !caps.stage || !caps.boot || caps.conv || caps.bnn) begin
      errors++; $error("ID 0x%08h, CAPS 0x%08h do not describe npu", le32(back, 0), le32(back, 8));
    end
    read(REGION_REGS, 4 * REG_STATUS, 4, back); status = le32(back, 0);
    if (status.boot != 1) begin errors++; $error("STATUS.boot = %0d, expected 1 (model loaded)", status.boot); end
    read(REGION_REGS, 4 * REG_SELFTEST, 4, back); st = le32(back, 0);
    if (st.passed != 2 || st.total != 3) begin errors++; $error("SELFTEST = %0d of %0d, expected 2 of 3", st.passed, st.total); end
    else $display("  self test from flash: 2 of 3, as stored");
    read(REGION_WEIGHTS, 0, 64, back);
    for (int i = 0; i < 64; i++) if (back[i] !== wbytes[i]) begin errors++; $error("weights from flash: byte %0d differs", i); break; end
    read(REGION_PROGRAM, 0, prog.size(), back);
    if (back != prog) begin errors++; $error("program from flash differs"); end

    // ---------------- a run with a new image ----------------
    new_image(img, d);
    want = classify(img);
    write(REGION_ACT_A, 0, d);
    run(0, 500, res, cyc);
    if (res !== want) begin errors++; $error("RUN after boot: %0d, expected %0d", res, want); end
    else $display("  run after boot, model from flash: digit %0d as computed, %0d clocks", res, cyc);
    write(REGION_ACT_A, 0, d);                              // layer 2 overwrote the image
    power_run(0, cyc);

    // ---------------- input staging: one run from each bank ----------------
    // the same network, with layer 1 reading buffer 3 (the staging bank named in the RUN frame)
    v3 = l1; v3.src = 8'd3;
    prog = {};
    push_ins(prog, OP_MATVEC, v3); push_ins(prog, OP_MATVEC, l2); push_ins(prog, OP_ARGMAX, am); push_ins(prog, OP_HALT, '0);
    write(REGION_PROGRAM, 16 * 8, prog);
    for (int bank = 1; bank >= 0; bank--) begin
      new_image(img, d);
      want = classify(img);
      write(REGION_STAGE, 1024 * bank, d);
      run(8, 500, res, cyc, bank);
      if (res !== want) begin errors++; $error("staging bank %0d: %0d, expected %0d", bank, res, want); end
      else $display("  staging bank %0d: digit %0d as computed", bank, res);
    end

    // ---------------- dual mode: two images in one pass ----------------
    // image 1 in buffer A and image 2 in buffer B, both at offset 0. Layer 1 writes both hidden
    // vectors at offset 1,024; layer 2 (flip) reads them there and writes the logits at offset 0.
    v3 = l1; v3.dual = 1'b1;
    prog = {};
    push_ins(prog, OP_MATVEC, v3);
    v3 = l2; v3.dual = 1'b1; v3.flip = 1'b1;
    push_ins(prog, OP_MATVEC, v3); push_ins(prog, OP_HALT, '0);
    write(REGION_PROGRAM, 16 * 16, prog);
    new_image(img, d);  write(REGION_ACT_A, 0, d);
    new_image(img2, d); write(REGION_ACT_B, 0, d);
    void'(classify(img)); h1 = h; z1 = z;
    void'(classify(img2));                                  // h and z now belong to image 2
    run(16, 500, res, cyc);
    wrong = 0;
    read(REGION_ACT_A, 1024, 16, back); foreach (back[i]) if (back[i] !== 8'(h1[i])) wrong++;
    read(REGION_ACT_B, 1024, 16, back); foreach (back[i]) if (back[i] !== 8'(h[i]))  wrong++;
    read(REGION_ACT_A, 0, 16, back);    foreach (back[i]) if (back[i] !== 8'(z1[i])) wrong++;
    read(REGION_ACT_B, 0, 16, back);    foreach (back[i]) if (back[i] !== 8'(z[i]))  wrong++;
    if (wrong) begin errors++; $error("dual mode: %0d of 64 values differ", wrong); end
    else $display("  dual mode: 2 x 16 hidden values and 2 x 16 logits as computed, %0d clocks", cyc);

    // ---------------- what must be refused ----------------
    v3 = l1; v3.src = 8'd7;
    prog = {};
    push_ins(prog, OP_MATVEC, v3); push_ins(prog, OP_HALT, '0);
    write(REGION_PROGRAM, 16 * 24, prog);
    run(24, 200, res, cyc);
    if (res !== RESULT_BAD_OPERAND) begin errors++; $error("illegal operand: RESULT 0x%08h", res); end
    s = {}; build_read(addr_of(REGION_ACT_A, 0), 4, s); s[5] ^= 8'h40; spi_xfer(s, rx); p = 0;
    expect_err("READ with a wrong CRC", rx, p, ERR_CRC);

    if (errors == 0) $display("TB_POST_NPU PASS");
    else             $display("TB_POST_NPU FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #500ms;
    $display("TB_POST_NPU FAIL (timeout)");
    $finish;
  end
endmodule
