// Post-route simulation of the `npu_cnn` bitstream: the placed and routed netlist with its
// delays (written by Radiant's backanno as Verilog and SDF), driven only through its pins, as
// the PC drives the board. The oscillator inside the netlist supplies the clock.
//
// It reads the registers, loads a small network (3x3 convolution with pooling, then a fully
// connected layer), runs it on random images and compares the digit, the pooled map and the
// logits with a reference model. A frame with a wrong CRC and a program with an illegal operand
// must be answered as the contract says.
//
// Run it with luajit tools/sim_post.lua npu_cnn. This checks function with real delays, with the vendor's
// models of the block RAMs and the multiplier in place of the RTL, and with flip-flops in the
// state they have after configuration. It does not replace the timing report: the simulation
// uses one clock frequency and one set of delays.
//
// The same file runs against the RTL (tools/regress.lua does that), which checks the
// testbench's own reference model before it is trusted with the netlist.
`timescale 1ns/1ps
module tb_post_cnn;
  import orrery_pkg::*;

  logic sck = 1'b0, mosi = 1'b0;
  wire  sck_w = sck, mosi_w = mosi;
  wire  miso_w, fcs_w;
  pullup (miso_w);                     // the FT232H input has a pull-up
  pullup (fcs_w);                      // R8 on the board keeps the flash deselected
  npu_cnn_top dut (.sck (sck_w), .mosi (mosi_w), .miso (miso_w), .fcs (fcs_w), .led_r (), .led_g (), .led_b ());
  wire miso_line = miso_w;

  `include "spi_host.svh"
  `include "post_link.svh"

  // ---------------- the network and its reference ----------------
  localparam int IW = 8, IH = 8, PW = 3, PH = 3, N_POOL = PH * PW * 8;     // 72 pooled values
  // The shifts are chosen for the random weights below: most sums land inside the int8 range
  // instead of at its ends, so a wrong sum shows as a wrong value.
  localparam int S1 = 9, S2 = 9, W_FC = 16, P_FC = 64;
  int Wc [8][9], Pc [8];               // conv: weight t of channel c, start values
  int Wf [16][N_POOL], Pf [16];        // fully connected: output o, input i
  int pooled [N_POOL], logits [16];

  function automatic int sat8(longint v);
    return (v > 127) ? 127 : (v < -128) ? -128 : int'(v);
  endfunction
  function automatic int classify(int img []);
    int best = 0;
    foreach (pooled[k]) pooled[k] = -1000;
    for (int y = 0; y < IH - 2; y++) for (int x = 0; x < IW - 2; x++) for (int c = 0; c < 8; c++) begin
      longint sum = Pc[c];
      int v, k;
      for (int t = 0; t < 9; t++) sum += Wc[c][t] * img[(y + t / 3) * IW + x + t % 3];
      v = sat8(sum >>> S1); if (v < 0) v = 0;
      k = ((y / 2) * PW + x / 2) * 8 + c;
      if (v > pooled[k]) pooled[k] = v;
    end
    for (int o = 0; o < 16; o++) begin
      longint sum = Pf[o];
      for (int i = 0; i < N_POOL; i++) sum += Wf[o][i] * pooled[i];
      logits[o] = sat8(sum >>> S2);
    end
    for (int o = 1; o < 10; o++) if (logits[o] > logits[best]) best = o;
    return best;
  endfunction

  initial begin
    byte unsigned d[$], back[$], prog[$], s[$], rx[$];
    automatic op_conv_t   cv = '0;
    automatic op_matvec_t fc = '0;
    op_matvec_t bad;
    automatic op_argmax_t am = '0;
    logic [31:0] res, cyc;
    reg_caps_t caps;
    int p, img [];

    // the netlist needs its power-on reset and the oscillator's first clocks
    #200us;

    // ---------------- registers ----------------
    read(REGION_REGS, 4 * REG_ID, 12, back);
    caps = le32(back, 8);
    if (le32(back, 0) !== REG_ID_VALUE || !caps.conv || !caps.matvec || caps.dual || caps.acc_bits != 31) begin
      errors++; $error("ID 0x%08h, CAPS 0x%08h do not describe npu_cnn", le32(back, 0), le32(back, 8));
    end

    // ---------------- the model ----------------
    for (int c = 0; c < 8; c++) begin
      for (int t = 0; t < 9; t++) Wc[c][t] = $urandom_range(0, 200) - 100;
      Pc[c] = $urandom_range(0, 4000) - 2000;
    end
    for (int o = 0; o < 16; o++) begin
      for (int i = 0; i < N_POOL; i++) Wf[o][i] = $urandom_range(0, 100) - 50;
      Pf[o] = $urandom_range(0, 4000) - 2000;
    end
    d = {};                                                    // conv rows 0..8: row t, lane c
    for (int t = 0; t < 9; t++) for (int c = 0; c < 8; c++) d.push_back(8'(Wc[c][t]));
    write(REGION_WEIGHTS, 0, d);
    d = {};                                                    // FC rows from W_FC: group g, input i, lane L
    for (int g = 0; g < 2; g++) for (int i = 0; i < N_POOL; i++) for (int L = 0; L < 8; L++) d.push_back(8'(Wf[8 * g + L][i]));
    write(REGION_WEIGHTS, 8 * W_FC, d);
    d = {};
    for (int c = 0; c < 8; c++) for (int n = 0; n < 4; n++) d.push_back(8'(Pc[c] >> (8 * n)));
    write(REGION_PARAMS, 0, d);
    d = {};
    for (int o = 0; o < 16; o++) for (int n = 0; n < 4; n++) d.push_back(8'(Pf[o] >> (8 * n)));
    write(REGION_PARAMS, 4 * P_FC, d);

    cv.src = 1; cv.dst = 2; cv.relu = 1; cv.pool = 1; cv.shift = S1; cv.in_w = IW; cv.in_h = IH; cv.w_row = 0; cv.param_base = 0;
    fc.src = 2; fc.dst = 1; fc.shift = S2; fc.n_in = N_POOL; fc.w_row = W_FC; fc.n_groups = 2; fc.param_base = P_FC;
    am.src = 1; am.length = 10;
    bad = fc; bad.src = 8'd7;
    push_ins(prog, OP_CONV, cv); push_ins(prog, OP_MATVEC, fc); push_ins(prog, OP_ARGMAX, am); push_ins(prog, OP_HALT, '0);
    push_ins(prog, OP_MATVEC, bad); push_ins(prog, OP_HALT, '0);                    // pc 4: an illegal operand
    write(REGION_PROGRAM, 0, prog);

    // ---------------- images ----------------
    img = new[IW * IH];
    for (int k = 0; k < 4; k++) begin
      automatic int wrong = 0;
      int want;
      d = {};
      foreach (img[i]) begin img[i] = $urandom_range(0, 127); d.push_back(8'(img[i])); end
      want = classify(img);
      write(REGION_ACT_A, 0, d);
      run(0, 2000, res, cyc);
      if (res !== want) begin errors++; $error("image %0d: digit %0d, expected %0d", k, res, want); end
      read(REGION_ACT_B, 0, N_POOL, back);
      foreach (back[i]) if (back[i] !== 8'(pooled[i])) wrong++;
      read(REGION_ACT_A, 0, 16, back);
      foreach (back[i]) if (back[i] !== 8'(logits[i])) wrong++;
      if (wrong) begin errors++; $error("image %0d: %0d pooled or logit values differ", k, wrong); end
      else $display("  image %0d: digit %0d, %0d pooled values and 16 logits as computed, %0d clocks", k, res, N_POOL, cyc);
      if (k == 0) begin write(REGION_ACT_A, 0, d); power_run(0, cyc); end      // the fully connected layer overwrote the image
    end

    // ---------------- what must be refused ----------------
    run(4, 200, res, cyc);
    if (res !== RESULT_BAD_OPERAND) begin errors++; $error("illegal operand: RESULT 0x%08h", res); end
    s = {}; build_read(addr_of(REGION_ACT_A, 0), 4, s); s[5] ^= 8'h40; spi_xfer(s, rx); p = 0;
    expect_err("READ with a wrong CRC", rx, p, ERR_CRC);

    if (errors == 0) $display("TB_POST_CNN PASS");
    else             $display("TB_POST_CNN FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #500ms;
    $display("TB_POST_CNN FAIL (timeout)");
    $finish;
  end
endmodule
