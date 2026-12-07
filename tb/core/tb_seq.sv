// Programs on the core, through the link: a small two-layer network run as a program and
// checked against a reference model, the result codes of programs that fail, RUNs that queue,
// the input staging buffer with its two banks, and what the link refuses while a program runs.
// The build has the MATVEC engine and staging, and no CONV or BNN engine.
`timescale 1ns/1ps
module tb_seq;
  import orrery_pkg::*;

  wire b_sck, b_mosi, b_cs_n;
  core_bench #(.HAS_MATVEC(1), .HAS_STAGE(1)) b (
    .boot_spi_sck (b_sck), .boot_spi_mosi (b_mosi), .boot_spi_cs_n (b_cs_n), .boot_spi_miso (1'b1));

  // ---------------- reference model ----------------
  byte signed W [int][8];        // weight row -> lanes
  byte signed BUF [4][2048];     // by buffer id: 1 = A, 2 = B, 3 = the staging bank in use
  int         P [512];           // start values
  int         SUM [256];         // the sums of the last layer (trace memory)

  task automatic load_weights(int w_row, int n_rows);
    byte unsigned d[$];
    for (int r = 0; r < n_rows; r++) for (int L = 0; L < 8; L++) begin
      W[w_row + r][L] = 8'($urandom_range(0, 80) - 40);
      d.push_back(W[w_row + r][L]);
    end
    b.write(REGION_WEIGHTS, 8 * w_row, d);
  endtask
  task automatic load_params(int base, int n);
    int w[$];
    for (int k = 0; k < n; k++) begin P[base + k] = $urandom_range(0, 4000) - 2000; w.push_back(P[base + k]); end
    b.write_words(REGION_PARAMS, base, w);
  endtask
  task automatic load_buffer(region_e region, int offset, int id, int n, bit nonneg);
    byte unsigned d[$];
    for (int i = 0; i < n; i++) begin BUF[id][i] = nonneg ? 8'($urandom_range(0, 127)) : 8'($urandom); d.push_back(BUF[id][i]); end
    b.write(region, offset, d);
  endtask

  function automatic op_matvec_t matvec(int src, int dst, bit relu, int shift, int n_in, int w_row, int n_groups, int param_base);
    op_matvec_t op = '0;
    op.src = 8'(src); op.dst = 8'(dst); op.relu = relu; op.shift = 8'(shift); op.n_in = 16'(n_in);
    op.w_row = 16'(w_row); op.n_groups = 8'(n_groups); op.param_base = 16'(param_base);
    return op;
  endfunction
  function automatic op_argmax_t argmax(int src, int length);
    op_argmax_t op = '0;
    op.src = 8'(src); op.length = 16'(length);
    return op;
  endfunction

  function automatic void ref_matvec(op_matvec_t op);
    byte signed out [256];
    for (int g = 0; g < op.n_groups; g++) for (int L = 0; L < 8; L++) begin
      longint sum = P[op.param_base + 8 * g + L], y;
      for (int i = 0; i < op.n_in; i++) sum += longint'(W[op.w_row + g * op.n_in + i][L]) * longint'(BUF[op.src][i]);
      SUM[8 * g + L] = int'(sum);
      y = sum >>> op.shift;
      if (y > 127) y = 127; else if (y < -128) y = -128;
      if (op.relu && y < 0) y = 0;
      out[8 * g + L] = 8'(y);
    end
    for (int k = 0; k < 8 * op.n_groups; k++) BUF[op.dst][k] = out[k];
  endfunction
  function automatic int ref_argmax(int id, int len);
    int best = 0;
    for (int i = 1; i < len; i++) if (BUF[id][i] > BUF[id][best]) best = i;
    return best;
  endfunction

  task automatic expect_result(string what, int pc, int flags, int est, logic [31:0] want);
    logic [31:0] res, cyc, r;
    b.run(pc, flags, est, res, cyc);
    if (res !== want) begin b.errors++; $error("%s: RESULT 0x%08h, expected 0x%08h", what, res, want); end
    else $display("  %-46s result 0x%08h in %0d clocks", what, res, cyc);
    b.read_reg(REG_RESULT, r);
    if (r !== res) begin b.errors++; $error("%s: the RESULT register reads 0x%08h, the reply said 0x%08h", what, r, res); end
    b.read_reg(REG_CYCLES, r);
    if (r !== cyc) begin b.errors++; $error("%s: the CYCLES register reads %0d, the reply said %0d", what, r, cyc); end
  endtask

  initial begin
    byte unsigned prog[$], back[$], d[$], s[$], rx[$], none[$];
    op_matvec_t l1, l2, bad, st;
    logic [31:0] v, runs0;
    int p, w[$];

    wait (b.rst_n);
    repeat (5) @(posedge b.clk);

    // a network 40 -> 16 (ReLU) -> 10: weights at rows 0 and 200, start values at 0 and 64
    load_weights(0, 40 * 2);
    load_weights(200, 16 * 2);
    load_params(0, 16);
    load_params(64, 16);
    l1 = matvec(1, 2, 1, 6, 40, 0, 2, 0);
    l2 = matvec(2, 1, 0, 5, 16, 200, 2, 64);
    bad = l1; bad.shift = 8'd40;                                      // an illegal operand
    st  = matvec(3, 2, 1, 6, 40, 0, 2, 0);                            // the first layer, from staging

    // pc 0: the network          pc 4: ARGMAX of six values in B     pc 6: an undefined opcode
    // pc 7: HALT                 pc 8: CONV (no such engine here)    pc 9: BNN (no such engine)
    // pc 10: an illegal operand  pc 12: the network, input from staging
    // pc 16: three ARGMAX over a whole buffer (about 6,200 clocks), then the network from
    //        staging: a program long enough to send several frames into
    b.push_ins(prog, OP_MATVEC, l1);  b.push_ins(prog, OP_MATVEC, l2);  b.push_ins(prog, OP_ARGMAX, argmax(1, 10));  b.push_ins(prog, OP_HALT, '0);
    b.push_ins(prog, OP_ARGMAX, argmax(2, 6));  b.push_ins(prog, OP_HALT, '0);
    b.push_ins(prog, opcode_e'(8'h7E), '0);
    b.push_ins(prog, OP_HALT, '0);
    b.push_ins(prog, OP_CONV, '0);
    b.push_ins(prog, OP_BNN, '0);
    b.push_ins(prog, OP_MATVEC, bad);  b.push_ins(prog, OP_HALT, '0);
    b.push_ins(prog, OP_MATVEC, st);   b.push_ins(prog, OP_MATVEC, l2);  b.push_ins(prog, OP_ARGMAX, argmax(1, 10));  b.push_ins(prog, OP_HALT, '0);
    repeat (3) b.push_ins(prog, OP_ARGMAX, argmax(1, 2048));
    b.push_ins(prog, OP_MATVEC, st);   b.push_ins(prog, OP_MATVEC, l2);  b.push_ins(prog, OP_ARGMAX, argmax(1, 10));  b.push_ins(prog, OP_HALT, '0);
    b.write(REGION_PROGRAM, 0, prog);
    b.read(REGION_PROGRAM, 0, prog.size(), back);
    if (back != prog) begin b.errors++; $error("the program differs after read-back"); end

    // ---------------- the network on several inputs ----------------
    b.read_reg(REG_RUNS, runs0);
    for (int img = 0; img < 4; img++) begin
      load_buffer(REGION_ACT_A, 0, 1, 40, 1);
      ref_matvec(l1); ref_matvec(l2);
      expect_result($sformatf("network, input %0d", img), 0, 0, 500, ref_argmax(1, 10));
      // the trace memory holds the sums of the last layer, and buffer B the hidden layer
      b.read_words(REGION_TRACE, 0, 16, w);
      for (int k = 0; k < 16; k++) if (w[k] !== SUM[k]) begin b.errors++; $error("input %0d: trace[%0d] = %0d, expected %0d", img, k, w[k], SUM[k]); break; end
      b.read(REGION_ACT_B, 0, 16, back);
      for (int k = 0; k < 16; k++) if (back[k] !== 8'(BUF[2][k])) begin b.errors++; $error("input %0d: hidden[%0d] = %0d, expected %0d", img, k, back[k], BUF[2][k]); break; end
    end
    b.read_reg(REG_RUNS, v);
    if (v !== runs0 + 4) begin b.errors++; $error("RUNS = %0d after 4 programs (was %0d)", v, runs0); end

    // ---------------- ARGMAX: the lowest index wins a tie ----------------
    d = '{8'(-5), 8'd9, 8'(-128), 8'd9, 8'd3, 8'd9}; b.write(REGION_ACT_B, 0, d);
    expect_result("ARGMAX with a tie", 4, 0, 100, 1);
    d = '{8'(-7), 8'(-3), 8'(-3), 8'(-100), 8'(-128), 8'(-4)}; b.write(REGION_ACT_B, 0, d);
    expect_result("ARGMAX of negative values", 4, 0, 100, 1);

    // ---------------- programs that do not reach a HALT ----------------
    expect_result("HALT alone", 7, 0, 100, 0);
    expect_result("an undefined opcode", 6, 0, 100, RESULT_BAD_OPCODE);
    expect_result("CONV in a bitstream without that engine", 8, 0, 100, RESULT_BAD_OPCODE);
    expect_result("BNN in a bitstream without that engine", 9, 0, 100, RESULT_BAD_OPCODE);
    load_buffer(REGION_ACT_B, 0, 2, 16, 0);
    expect_result("an illegal operand (shift 40)", 10, 0, 100, RESULT_BAD_OPERAND);
    b.read(REGION_ACT_B, 0, 16, back);
    for (int k = 0; k < 16; k++) if (back[k] !== 8'(BUF[2][k])) begin b.errors++; $error("the refused instruction wrote to its destination"); break; end
    // 32 instructions and no HALT: fill the program memory with ARGMAX
    begin
      byte unsigned loop[$];
      repeat (32) b.push_ins(loop, OP_ARGMAX, argmax(1, 1));
      b.write(REGION_PROGRAM, 0, loop);
      expect_result("32 instructions without a HALT", 0, 0, 32 * 20, RESULT_NO_HALT);
      b.write(REGION_PROGRAM, 0, prog);
    end

    // ---------------- staging: two banks, chosen by the RUN flag ----------------
    begin
      int want [2];
      for (int bank = 0; bank < 2; bank++) begin
        load_buffer(REGION_STAGE, 1024 * bank, 3, 40, 1);
        ref_matvec(st); ref_matvec(l2);
        want[bank] = ref_argmax(1, 10);
      end
      expect_result("input from staging bank 0", 12, 0, 500, want[0]);
      expect_result("input from staging bank 1", 12, 1, 500, want[1]);

      // ---------------- a RUN waits in the queue, and staging is written meanwhile ----------------
      // One transfer, sent without pauses while the long program runs:
      //   RUN the long program on bank 0;  RUN the network on bank 1, which must wait;
      //   a write to buffer A, which the link must refuse;  a read of STATUS;
      //   a new input into bank 1 for the RUN that waits.
      // The frames get their replies in order, and the two RUN replies follow.
      load_buffer(REGION_ACT_A, 0, 1, 2048, 0);                          // defined values for the long ARGMAX
      load_buffer(REGION_STAGE, 0, 3, 40, 1);                            // bank 0
      ref_matvec(st); ref_matvec(l2); want[0] = ref_argmax(1, 10);
      d = {};
      for (int i = 0; i < 40; i++) begin BUF[3][i] = 8'($urandom_range(0, 127)); d.push_back(BUF[3][i]); end   // bank 1, sent below
      ref_matvec(st); ref_matvec(l2); want[1] = ref_argmax(1, 10);
      s = {};
      b.frame(CMD_RUN, '{8'd16, 8'd0}, 0, s);
      b.frame(CMD_RUN, '{8'd12, 8'd1}, 0, s);
      b.frame(CMD_WRITE, '{8'h00, 8'h00, 8'h02, 8'hEE}, 0, s);                        // one byte to buffer A
      b.frame(CMD_READ, '{8'(4 * REG_STATUS), 8'h00, 8'h10, 8'd4}, 0, s);             // STATUS
      begin
        automatic byte unsigned pl[$] = '{8'h00, 8'h04, 8'h06};                       // staging, offset 1024
        foreach (d[i]) pl.push_back(d[i]);
        b.frame(CMD_WRITE, pl, 120, s);
      end
      b.spi_xfer(s, rx); p = 0;
      b.expect_err("WRITE to buffer A while a program runs", rx, p, ERR_BUSY);
      begin
        byte unsigned rcmd, body[$]; bit crc_ok; reg_status_t status;
        if (!b.parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_READ || !crc_ok) begin b.errors++; $error("no reply to the read of STATUS"); end
        else begin
          status = b.le32(body, 0);
          if (!status.running || !status.queued || status.error != 8'(ERR_BUSY)) begin
            b.errors++; $error("STATUS = 0x%08h during the program: expected running, queued and error = BUSY", b.le32(body, 0));
          end
        end
      end
      b.expect_reply("WRITE to staging while a program runs", rx, p, CMD_WRITE, none);
      for (int k = 0; k < 2; k++) begin
        byte unsigned rcmd, body[$]; bit crc_ok;
        if (!b.parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_RUN || !crc_ok) begin b.errors++; $error("no reply to RUN %0d", k); end
        // the long program reports four results; the last one is in the low half of RESULT
        else if ((b.le32(body, 0) & 32'hFFFF) !== want[k]) begin b.errors++; $error("RUN %0d: RESULT 0x%08h, expected digit %0d", k, b.le32(body, 0), want[k]); end
      end
      $display("  %-46s results %0d and %0d", "a RUN that waits, staging rewritten meanwhile", want[0], want[1]);
      b.read(REGION_ACT_A, 0, 1, back);
      if (back[0] === 8'hEE) begin b.errors++; $error("the refused write reached buffer A"); end
    end

    // ---------------- a region this bitstream does not contain ----------------
    d = '{8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00};
    s = {}; b.build_write(b.addr_of(REGION_BITS, 0), d, s); b.spi_xfer(s, rx); p = 0;
    b.expect_err("WRITE to the bit buffers, which this bitstream lacks", rx, p, ERR_ADDRESS);

    if (b.errors == 0) $display("TB_SEQ PASS");
    else               $display("TB_SEQ FAIL (%0d errors)", b.errors);
    $finish;
  end

  // a RUN frame without filler: its reply is collected later in the same transfer
  function automatic void build_run_frame(input int pc, input int flags, ref byte unsigned s[$]);
    byte unsigned pl[$] = '{8'(pc), 8'(flags)};
    b.frame(CMD_RUN, pl, 0, s);
  endfunction

  initial begin
    #2s;
    $display("TB_SEQ FAIL (timeout)");
    $finish;
  end
endmodule
