// The host link alone (PHY, reply FIFO, framer) against the contract: framing and resynchronising,
// the four commands, every error code, the access rules, and RUN with its deferred reply and queue.
// A small memory and a program that takes a set number of clocks stand in for the rest of the chip.
`timescale 1ns/1ps
module tb_link;
  import orrery_pkg::*;

  logic clk = 1'b0, rst_n = 1'b0;
  logic sck = 1'b0, mosi = 1'b0;
  logic miso, miso_oe;
  // 24 MHz, the oscillator's nominal frequency. +CLK_MHZ=<f> sets another one for a run: the
  // oscillator may be 10 % slow or fast, and the link has to work with the PC's SPI clock at both ends.
  realtime clk_half = 20.833;
  initial begin
    real f;
    if ($value$plusargs("CLK_MHZ=%f", f)) clk_half = 500.0 / f;
  end
  always #(clk_half) clk = ~clk;

  // this bitstream has every region except the bit buffers
  localparam logic [15:0] REGIONS = REGIONS_DEFINED & ~(16'd1 << REGION_BITS);

  logic        mem_req, mem_we;
  logic [20:0] mem_addr;
  logic [7:0]  mem_wdata, mem_rdata;
  logic        run_start, run_bank, run_done, outstanding, queued;
  logic [4:0]  run_pc;
  logic [63:0] run_reply;
  logic [15:0] frame_cnt, err_cnt;
  err_e        last_error;
  logic        rx_strobe, tx_strobe;
  logic [7:0] s_rx_data = '0, s_tx_data;                     // the byte stream of the Fomu: not used here
  logic       s_rx_valid = 1'b0, s_rx_ready, s_tx_valid, s_tx_ready = 1'b0;
  link_core #(.REGIONS(REGIONS)) dut (.*);

  wire miso_line = miso_oe ? miso : 1'b1;   // the FT232H input has a pull-up

  `include "spi_host.svh"

  // ---------------- a memory: any address, zero until written ----------------
  logic [7:0] mem [int];
  int n_writes = 0;
  always @(posedge clk) begin
    if (mem_req && mem_we) begin mem[mem_addr] = mem_wdata; n_writes++; end
    if (mem_req) mem_rdata <= mem.exists(mem_addr) ? mem[mem_addr] : 8'h00;
  end

  // ---------------- a program: halts run_len clocks after it starts ----------------
  int run_len = 100;
  int left = 0, n_runs = 0;
  int started_pc [$], started_bank [$];
  always @(posedge clk) begin
    run_done <= 1'b0;
    if (run_start) begin
      if (left != 0) begin errors++; $error("a program was started while one was running"); end
      started_pc.push_back(run_pc); started_bank.push_back(run_bank);
      left <= run_len;
    end else if (left != 0) begin
      left <= left - 1;
      if (left == 1) begin
        run_done  <= 1'b1;
        n_runs    <= n_runs + 1;
        run_reply <= {32'(run_len), 16'hBEEF, 8'(n_runs), 3'd0, 5'(started_pc[$])};   // {CYCLES, RESULT}
      end
    end
  end
  // the framer relies on RESULT and CYCLES holding still until the next program starts
  a_reply_stable: assert property (@(posedge clk) disable iff (!rst_n)
    dut.u_framer.state == dut.u_framer.S_RUNBODY |-> left == 0) else $error("a program runs while the reply of the previous one is sent");

  a_no_push_when_full: assert property (@(posedge clk) disable iff (!rst_n)
    dut.push |-> !dut.full) else $error("push into a full reply FIFO");
  a_no_pop_when_empty: assert property (@(posedge clk) disable iff (!rst_n)
    dut.pop |-> !dut.empty) else $error("pop from an empty reply FIFO");
  a_sync_is_not_data: assert property (@(posedge clk) disable iff (!rst_n)
    dut.g_spi.u_phy.sync_found |-> !dut.g_spi.u_phy.rx_valid) else $error("a sync byte was passed on as data");


  // filler bytes on the wire that last at least `clocks` clocks of the chip
  function automatic int bytes_for(input int clocks);
    return int'($ceil(clocks * clk_half / (8.0 * sck_half))) + 8;
  endfunction

  function automatic void rnd(input int n, ref byte unsigned q[$]);
    q = {};
    repeat (n) q.push_back(8'($urandom));
  endfunction

  // one frame, sent alone, that must be refused with `code`
  task automatic refused(string what, byte unsigned cmd, byte unsigned pl[$], err_e code);
    byte unsigned s[$], rx[$];
    int p = 0, e0 = err_cnt, f0 = frame_cnt;
    build(cmd, pl, 1, s); spi_xfer(s, rx);
    expect_err(what, rx, p, code);
    if (err_cnt != e0 + 1 || frame_cnt != f0 || last_error != code) begin
      errors++; $error("%s: counters: %0d errors (was %0d), %0d frames (was %0d), last error %0d", what, err_cnt, e0, frame_cnt, f0, last_error);
    end
  endtask
  function automatic void addr_pl(input int unsigned a, ref byte unsigned pl[$]);
    pl = '{8'(a), 8'(a >> 8), 8'(a >> 16)};
  endfunction
  task automatic bad_write(string what, int unsigned a, int n, err_e code);
    byte unsigned pl[$];
    int w0 = n_writes;
    addr_pl(a, pl); repeat (n) pl.push_back(8'h5C);
    refused(what, CMD_WRITE, pl, code);
    if (n_writes != w0) begin errors++; $error("%s: %0d bytes were written", what, n_writes - w0); end
  endtask
  task automatic bad_read(string what, int unsigned a, int n, err_e code);
    byte unsigned pl[$];
    addr_pl(a, pl); pl.push_back(8'(n));
    refused(what, CMD_READ, pl, code);
  endtask

  initial begin
    byte unsigned s[$], rx[$], pl[$], none[$], a[$], b[$], rcmd, body[$];
    bit crc_ok;
    int p, w0;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);

    // ---------------- framing ----------------
    // five stray bits first: the sync word is found at any bit offset
    spi_bits(5, 32'b10110);
    rnd(16, a); s = {}; build(CMD_ECHO, a, 16, s); spi_xfer(s, rx); p = 0;
    expect_reply("ECHO after stray bits", rx, p, CMD_ECHO, a);

    // two frames back to back in one transfer, the second of the largest size
    rnd(16, a); rnd(255, b);
    s = {}; build(CMD_ECHO, a, 16, s); build(CMD_ECHO, b, 255, s); spi_xfer(s, rx); p = 0;
    expect_reply("ECHO 16",  rx, p, CMD_ECHO, a);
    expect_reply("ECHO 255", rx, p, CMD_ECHO, b);

    s = {}; build(CMD_ECHO, none, 0, s); spi_xfer(s, rx); p = 0;
    expect_reply("ECHO of nothing", rx, p, CMD_ECHO, none);

    // a payload that contains the sync word does not start a new frame
    pl = '{8'hA5, 8'hC3, 8'hA5, 8'hC3, 8'h5A};
    s = {}; build(CMD_ECHO, pl, 5, s); spi_xfer(s, rx); p = 0;
    expect_reply("ECHO with the sync word inside", rx, p, CMD_ECHO, pl);
    if (frame_cnt != 5 || err_cnt != 0) begin errors++; $error("counters after 5 frames: %0d frames, %0d errors", frame_cnt, err_cnt); end

    // ---------------- WRITE and READ ----------------
    rnd(252, a);
    s = {}; build_write(addr_of(REGION_ACT_A, 100), a, s); build_read(addr_of(REGION_ACT_A, 100), 252, s);
    spi_xfer(s, rx); p = 0;
    expect_reply("WRITE 252 bytes", rx, p, CMD_WRITE, none);
    expect_reply("READ them back",  rx, p, CMD_READ, a);
    // the last byte of a region, and the largest read
    rnd(1, b);
    s = {}; build_write(addr_of(REGION_WEIGHTS, 131071), b, s); build_read(addr_of(REGION_WEIGHTS, 131071), 1, s);
    spi_xfer(s, rx); p = 0;
    expect_reply("WRITE the last byte of WEIGHTS", rx, p, CMD_WRITE, none);
    expect_reply("READ it back", rx, p, CMD_READ, b);
    rnd(255, a);
    foreach (a[i]) mem[addr_of(REGION_PARAMS, 1793 + i)] = a[i];
    s = {}; build_read(addr_of(REGION_PARAMS, 1793), 255, s); spi_xfer(s, rx); p = 0;
    expect_reply("READ 255 bytes up to the end of PARAMS", rx, p, CMD_READ, a);
    // CONTROL is the one writable register
    pl = '{8'h03};
    s = {}; build_write(addr_of(REGION_REGS, 4 * REG_CONTROL), pl, s); spi_xfer(s, rx); p = 0;
    expect_reply("WRITE CONTROL", rx, p, CMD_WRITE, none);
    if (mem[addr_of(REGION_REGS, 4 * REG_CONTROL)] !== 8'h03) begin errors++; $error("CONTROL was not written"); end

    // ---------------- errors ----------------
    // CRC: one bit of the payload flipped after the frame was built
    rnd(8, a);
    s = {}; build_write(addr_of(REGION_ACT_B, 0), a, s); s[9] ^= 8'h10; spi_xfer(s, rx); p = 0;
    expect_err("WRITE with a wrong CRC", rx, p, ERR_CRC);
    s = {}; build_read(addr_of(REGION_ACT_A, 100), 8, s); s[4] ^= 8'h01; spi_xfer(s, rx); p = 0;
    expect_err("READ with a wrong CRC", rx, p, ERR_CRC);
    s = {}; build_run(0, 0, 8, s); s[6] ^= 8'h80; spi_xfer(s, rx); p = 0;
    expect_err("RUN with a wrong CRC", rx, p, ERR_CRC);
    if (started_pc.size() != 0) begin errors++; $error("a RUN with a wrong CRC started a program"); end
    // an ECHO has sent its reply by the time the CRC arrives: the reply's own CRC is made wrong
    rnd(12, a);
    s = {}; build(CMD_ECHO, a, 12, s); s[7] ^= 8'h04; spi_xfer(s, rx); p = 0;
    if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_ECHO || crc_ok) begin
      errors++; $error("ECHO with a wrong CRC: the reply should arrive with a CRC that does not match");
    end
    if (err_cnt != 4 || last_error != ERR_CRC) begin errors++; $error("counters after 4 CRC errors: %0d, last %0d", err_cnt, last_error); end

    pl = '{8'h11, 8'h22};
    refused("unknown command", 8'h77, pl, ERR_COMMAND);
    refused("unknown command without payload", 8'h02, none, ERR_COMMAND);

    bad_write("WRITE above the address space",       32'h20_0000 + addr_of(REGION_ACT_A, 0), 4, ERR_ADDRESS);
    bad_write("WRITE to an undefined region",        addr_of(region_e'(4'd12), 0), 4, ERR_ADDRESS);
    bad_write("WRITE to a region this bitstream lacks", addr_of(REGION_BITS, 0), 8, ERR_ADDRESS);
    bad_write("WRITE past the end of a region",      addr_of(REGION_ACT_A, 2040), 9, ERR_ADDRESS);
    bad_write("WRITE that starts outside a region",  addr_of(REGION_PROGRAM, 512), 1, ERR_ADDRESS);
    bad_write("WRITE to the read-only TRACE",        addr_of(REGION_TRACE, 0), 4, ERR_ADDRESS);
    bad_write("WRITE to a read-only register",       addr_of(REGION_REGS, 4 * REG_RESULT), 4, ERR_ADDRESS);
    bad_write("WRITE across the end of CONTROL",     addr_of(REGION_REGS, 4 * REG_CONTROL), 5, ERR_ADDRESS);
    bad_write("WRITE into the middle of CONTROL",    addr_of(REGION_REGS, 4 * REG_CONTROL + 1), 1, ERR_ADDRESS);
    bad_write("WRITE without data",                  addr_of(REGION_ACT_A, 0), 0, ERR_ADDRESS);
    pl = '{8'h00, 8'h00};
    refused("WRITE without a full address", CMD_WRITE, pl, ERR_ADDRESS);
    bad_read("READ of the write-only STAGE",         addr_of(REGION_STAGE, 0), 4, ERR_ADDRESS);
    bad_read("READ past the end of a region",        addr_of(REGION_TRACE, 1020), 5, ERR_ADDRESS);
    bad_read("READ of nothing",                      addr_of(REGION_ACT_A, 0), 0, ERR_ADDRESS);
    bad_read("READ of a register from its second byte", addr_of(REGION_REGS, 4 * REG_UPTIME + 1), 3, ERR_ADDRESS);
    addr_pl(addr_of(REGION_ACT_A, 0), pl);
    refused("READ without a count", CMD_READ, pl, ERR_ADDRESS);
    pl = '{8'd32, 8'd0};
    refused("RUN from instruction 32", CMD_RUN, pl, ERR_ADDRESS);
    pl = '{8'd0};
    refused("RUN without flags", CMD_RUN, pl, ERR_ADDRESS);
    if (started_pc.size() != 0) begin errors++; $error("a refused RUN started a program"); end

    // ---------------- RUN ----------------
    // The reply comes when the program halts. Until then: registers and staging only, and one
    // more RUN, which waits. The replies of the two RUNs come last, in order.
    // The first program must still run when the third RUN arrives, about 170 bytes after the
    // first. With a slow SPI clock that takes more than 20,000 clocks, so the program is as long
    // as 250 bytes on the wire with their pauses, if that is longer.
    run_len = 20_000;
    begin
      automatic int wire_clocks = int'(250 * (8.0 * sck_half + 250.0) / clk_half);
      if (wire_clocks > run_len) run_len = wire_clocks;
    end
    mem[addr_of(REGION_REGS, 4 * REG_STATUS)] = 8'h10;
    rnd(4, a);
    w0 = n_writes;
    s = {};
    build_run(3, 1, 0, s);
    build_read(addr_of(REGION_REGS, 4 * REG_STATUS), 4, s);
    build_write(addr_of(REGION_STAGE, 1024), a, s);
    build_write(addr_of(REGION_ACT_A, 0), a, s);
    build_read(addr_of(REGION_ACT_A, 100), 4, s);
    build_write(addr_of(REGION_REGS, 4 * REG_CONTROL), a, s);
    build_run(7, 0, 0, s);
    build_run(9, 1, 0, s);
    repeat (bytes_for(2 * run_len + 2000)) s.push_back(8'h00);        // both programs, one after the other
    spi_xfer(s, rx); p = 0;
    expect_reply("READ of a register during a program", rx, p, CMD_READ, '{8'h10, 8'h00, 8'h00, 8'h00});
    expect_reply("WRITE to staging during a program",   rx, p, CMD_WRITE, none);
    expect_err("WRITE to a buffer during a program",    rx, p, ERR_BUSY);
    expect_err("READ of a buffer during a program",     rx, p, ERR_BUSY);
    expect_reply("WRITE to CONTROL during a program",   rx, p, CMD_WRITE, none);
    expect_err("a third RUN",                           rx, p, ERR_BUSY);
    expect_reply("reply of the first RUN",  rx, p, CMD_RUN, '{8'h03, 8'h00, 8'hEF, 8'hBE, 8'(run_len), 8'(run_len >> 8), 8'(run_len >> 16), 8'(run_len >> 24)});
    expect_reply("reply of the queued RUN", rx, p, CMD_RUN, '{8'h07, 8'h01, 8'hEF, 8'hBE, 8'(run_len), 8'(run_len >> 8), 8'(run_len >> 16), 8'(run_len >> 24)});
    if (n_writes != w0 + 8) begin errors++; $error("%0d bytes written during the program, expected 8", n_writes - w0); end
    if (started_pc.size() != 2 || started_pc[0] != 3 || started_bank[0] != 1 || started_pc[1] != 7 || started_bank[1] != 0) begin
      errors++; $error("programs started: %p with banks %p, expected pc 3 bank 1 then pc 7 bank 0", started_pc, started_bank);
    end
    if (outstanding) begin errors++; $error("a RUN is still outstanding"); end
    // after the programs the buffers are open again
    s = {}; build_read(addr_of(REGION_ACT_A, 100), 2, s); spi_xfer(s, rx); p = 0;
    if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_READ || !crc_ok) begin errors++; $error("READ of a buffer after the programs"); end

    // The reply of a finished program is pushed between frames, and a frame may begin while it
    // is pushed. Programs of many lengths against frames sent back to back move that moment
    // across every position of the next frame.
    for (int k = 0; k < 48; k++) begin
      automatic int echoes = 10;
      byte unsigned e[$][$];
      e = {};
      run_len = 700 + 37 * k;
      s = {};
      frame(CMD_RUN, '{8'(k % 32), 8'(k % 2)}, 0, s);
      for (int j = 0; j < echoes; j++) begin
        byte unsigned q[$];
        rnd(6 + j, q); e.push_back(q);
        frame(CMD_ECHO, q, j == echoes - 1 ? 40 : 0, s);         // no filler between the frames
      end
      spi_xfer(s, rx); p = 0;
      begin
        automatic int got_echo = 0, got_run = 0;
        while (parse(rx, p, rcmd, body, crc_ok)) begin
          if (!crc_ok) begin errors++; $error("program of %0d clocks: a reply with a wrong CRC", run_len); end
          else if (rcmd == CMD_ECHO) begin
            if (got_echo >= echoes || body != e[got_echo]) begin errors++; $error("program of %0d clocks: ECHO %0d damaged", run_len, got_echo); end
            got_echo++;
          end else if (rcmd == CMD_RUN) begin
            if (body.size() != 8 || body[0] != 8'(k % 32)) begin errors++; $error("program of %0d clocks: wrong RUN reply", run_len); end
            got_run++;
          end else begin errors++; $error("program of %0d clocks: unexpected reply 0x%02h", run_len, rcmd); end
        end
        if (got_echo != echoes || got_run != 1) begin
          errors++; $error("program of %0d clocks: %0d of %0d ECHO replies and %0d RUN replies", run_len, got_echo, echoes, got_run);
        end
      end
    end

    $display("  clock %.1f MHz, SPI clock %.1f MHz: %0d frames accepted, %0d refused, %0d programs run",
             500.0 / clk_half, 500.0 / sck_half, frame_cnt, err_cnt, n_runs);
    if (errors == 0) $display("TB_LINK PASS");
    else             $display("TB_LINK FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #2s;
    $display("TB_LINK FAIL (timeout)");
    $finish;
  end
endmodule
