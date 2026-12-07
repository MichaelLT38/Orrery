// The `npu_bnn` bitstream driven only through its pins, as the PC drives the board. The same file
// runs on the RTL (tools/regress.lua) and on the placed and routed netlist with its delays
// (luajit tools/sim_post.lua npu_bnn).
//
// It reads the registers, loads a small binarized network (128 input bits, 80 hidden neurons, 10
// outputs), runs it on random inputs and compares the digit, the hidden bits and the ten scores
// with a reference model. A program with an illegal operand and a frame with a wrong CRC must be
// answered as the contract says.
`timescale 1ns/1ps
module tb_post_bnn;
  import orrery_pkg::*;

  logic sck = 1'b0, mosi = 1'b0;
  wire  sck_w = sck, mosi_w = mosi;
  wire  miso_w, fcs_w;
  pullup (miso_w);                     // the FT232H input has a pull-up
  pullup (fcs_w);                      // R8 on the board keeps the flash deselected
  npu_bnn_top dut (.sck (sck_w), .mosi (mosi_w), .miso (miso_w), .fcs (fcs_w), .led_r (), .led_g (), .led_b ());
  wire miso_line = miso_w;

  `include "spi_host.svh"
  `include "post_link.svh"

  // ---------------- the network and its reference ----------------
  localparam int ROWS = 2, NH = 80, NO = 10;          // 2 rows of 64 input bits; the hidden bits fill 2 rows too
  localparam int W_H = 0, W_O = 200, P_H = 0, P_O = 100;
  logic [63:0] Wh [NH][ROWS], Wo [NO][ROWS];
  int          Th [NH], Bo [NO];
  logic [63:0] hidden [ROWS];
  int          score [NO];

  function automatic int popcount64(logic [63:0] v);
    int c = 0;
    for (int i = 0; i < 64; i++) c += v[i];
    return c;
  endfunction
  function automatic int classify(logic [63:0] x [ROWS]);
    int best = 0;
    for (int r = 0; r < ROWS; r++) hidden[r] = '1;               // bits past the last neuron stay 1
    for (int n = 0; n < NH; n++) begin
      int pc = 0;
      for (int r = 0; r < ROWS; r++) pc += popcount64(~(Wh[n][r] ^ x[r]));
      hidden[n / 64][n % 64] = (pc >= Th[n]);
    end
    for (int n = 0; n < NO; n++) begin
      int pc = 0;
      for (int r = 0; r < ROWS; r++) pc += popcount64(~(Wo[n][r] ^ hidden[r]));
      score[n] = 2 * pc + Bo[n];
      if (score[n] > score[best]) best = n;
    end
    return best;
  endfunction
  function automatic void push_row(ref byte unsigned d[$], input logic [63:0] row);
    for (int k = 0; k < 8; k++) d.push_back(row[8*k +: 8]);
  endfunction

  initial begin
    byte unsigned d[$], back[$], prog[$], s[$], rx[$];
    automatic op_bnn_t hid = '0, out = '0;
    op_bnn_t bad;
    logic [31:0] res, cyc;
    reg_caps_t caps;
    int p;
    logic [63:0] x [ROWS];

    // the netlist needs its power-on reset and the oscillator's first clocks
    #200us;

    // ---------------- registers ----------------
    read(REGION_REGS, 4 * REG_ID, 12, back);
    caps = le32(back, 8);
    if (le32(back, 0) !== REG_ID_VALUE || !caps.bnn || caps.matvec || caps.conv) begin
      errors++; $error("ID 0x%08h, CAPS 0x%08h do not describe npu_bnn", le32(back, 0), le32(back, 8));
    end

    // ---------------- the model ----------------
    for (int n = 0; n < NH; n++) begin
      for (int r = 0; r < ROWS; r++) Wh[n][r] = {$urandom(), $urandom()};
      Th[n] = 64 + $urandom_range(0, 12) - 6;                    // near the mean of a popcount of 128 bits
    end
    for (int n = 0; n < NO; n++) begin
      for (int r = 0; r < ROWS; r++) Wo[n][r] = {$urandom(), $urandom()};
      Bo[n] = $urandom_range(0, 40) - 20;
    end
    d = {}; for (int n = 0; n < NH; n++) for (int r = 0; r < ROWS; r++) push_row(d, Wh[n][r]);
    write(REGION_WEIGHTS, 8 * W_H, d);
    d = {}; for (int n = 0; n < NO; n++) for (int r = 0; r < ROWS; r++) push_row(d, Wo[n][r]);
    write(REGION_WEIGHTS, 8 * W_O, d);
    d = {}; for (int n = 0; n < NH; n++) for (int k = 0; k < 4; k++) d.push_back(8'(Th[n] >> (8 * k)));
    write(REGION_PARAMS, 4 * P_H, d);
    d = {}; for (int n = 0; n < NO; n++) for (int k = 0; k < 4; k++) d.push_back(8'(Bo[n] >> (8 * k)));
    write(REGION_PARAMS, 4 * P_O, d);

    hid.src = 0; hid.dst = 1; hid.rows = ROWS; hid.n_out = NH; hid.w_row = W_H; hid.param_base = P_H;
    out.out_layer = 1; out.src = 1; out.dst = 0; out.rows = ROWS; out.n_out = NO; out.w_row = W_O; out.param_base = P_O;
    bad = hid; bad.rows = 8'd17;
    push_ins(prog, OP_BNN, hid); push_ins(prog, OP_BNN, out); push_ins(prog, OP_HALT, '0);
    push_ins(prog, OP_BNN, bad); push_ins(prog, OP_HALT, '0);                       // pc 3: an illegal operand
    write(REGION_PROGRAM, 0, prog);

    // ---------------- inputs ----------------
    for (int k = 0; k < 4; k++) begin
      automatic int wrong = 0;
      int want;
      d = {};
      for (int r = 0; r < ROWS; r++) begin x[r] = {$urandom(), $urandom()}; push_row(d, x[r]); end
      want = classify(x);
      write(REGION_BITS, 0, d);                                  // bit buffer 0
      run(0, 400, res, cyc);
      if (res !== want) begin errors++; $error("input %0d: digit %0d, expected %0d", k, res, want); end
      read(REGION_BITS, 128, 8 * ROWS, back);                    // bit buffer 1: the hidden bits
      for (int r = 0; r < ROWS; r++) for (int b = 0; b < 8; b++) if (back[8 * r + b] !== hidden[r][8*b +: 8]) wrong++;
      read(REGION_TRACE, 0, 4 * NO, back);
      for (int n = 0; n < NO; n++) if (le32(back, 4 * n) !== score[n]) wrong++;
      if (wrong) begin errors++; $error("input %0d: %0d hidden bytes or scores differ", k, wrong); end
      else $display("  input %0d: digit %0d, %0d hidden bits and %0d scores as computed, %0d clocks", k, res, NH, NO, cyc);
      if (k == 0) power_run(0, cyc);
    end

    // ---------------- what must be refused ----------------
    run(3, 200, res, cyc);
    if (res !== RESULT_BAD_OPERAND) begin errors++; $error("illegal operand: RESULT 0x%08h", res); end
    s = {}; build_read(addr_of(REGION_BITS, 0), 4, s); s[5] ^= 8'h40; spi_xfer(s, rx); p = 0;
    expect_err("READ with a wrong CRC", rx, p, ERR_CRC);

    if (errors == 0) $display("TB_POST_BNN PASS");
    else             $display("TB_POST_BNN FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #500ms;
    $display("TB_POST_BNN FAIL (timeout)");
    $finish;
  end
endmodule
