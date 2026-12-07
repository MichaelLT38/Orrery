// The memories and the registers of the core, through the link: every writable region is
// written and read back, and the registers are checked against the parameters of the build.
`timescale 1ns/1ps
module tb_mem;
  import orrery_pkg::*;

  wire b_sck, b_mosi, b_cs_n;
  core_bench #(.HAS_MATVEC(1), .HAS_BNN(1), .HAS_STAGE(1)) b (
    .boot_spi_sck (b_sck), .boot_spi_mosi (b_mosi), .boot_spi_cs_n (b_cs_n), .boot_spi_miso (1'b1));

  function automatic void rnd(input int n, ref byte unsigned q[$]);
    q = {};
    repeat (n) q.push_back(8'($urandom));
  endfunction
  task automatic expect_bytes(string what, byte unsigned got[$], byte unsigned want[$]);
    if (got != want) begin b.errors++; $error("%s: read back %0d bytes that differ from the %0d written", what, got.size(), want.size()); end
  endtask

  initial begin
    byte unsigned d[$], back[$], pat[$], last[$], da[$], db[$], one[$];
    int w[$], words[$];
    logic [31:0] v, v2;
    reg_caps_t   caps;
    reg_status_t status;

    wait (b.rst_n);
    repeat (5) @(posedge b.clk);

    // ---------------- registers that describe the bitstream ----------------
    b.read_reg(REG_ID, v);
    if (v !== REG_ID_VALUE) begin b.errors++; $error("ID = 0x%08h, expected 0x%08h (\"ORRY\")", v, REG_ID_VALUE); end
    b.read_reg(REG_VERSION, v);
    if (v !== {16'd0, VERSION_MAJOR, VERSION_MINOR}) begin b.errors++; $error("VERSION = 0x%08h", v); end
    b.read_reg(REG_CAPS, v); caps = v;
    if (!caps.matvec || caps.conv || !caps.bnn || caps.lutnet || caps.dual || !caps.stage || caps.boot || caps.pes != 8 || caps.acc_bits != 31) begin
      b.errors++; $error("CAPS = 0x%08h does not describe this build", v);
    end
    b.read_reg(REG_STATUS, v); status = v;
    if (status.boot != 3 || status.running || status.queued || status.error != 0) begin b.errors++; $error("STATUS = 0x%08h", v); end

    // ---------------- weights ----------------
    // 300 bytes from offset 0xF3: crosses rows and all four SPRAM blocks
    rnd(300, d);
    b.write(REGION_WEIGHTS, 32'hF3, d);
    b.read(REGION_WEIGHTS, 32'hF3, 300, back);
    expect_bytes("weights, 300 bytes", back, d);
    // a row is written one byte lane at a time: overwrite one byte of 16
    for (int i = 0; i < 16; i++) pat.push_back(8'hA0 + 8'(i));
    one = '{8'h55};
    b.write(REGION_WEIGHTS, 32'h1000, pat);
    b.write(REGION_WEIGHTS, 32'h1005, one);
    pat[5] = 8'h55;
    b.read(REGION_WEIGHTS, 32'h1000, 16, back);
    expect_bytes("weights, one byte overwritten", back, pat);
    rnd(8, last);
    b.write(REGION_WEIGHTS, 32'h1FFF8, last);
    b.read(REGION_WEIGHTS, 32'h1FFF8, 8, back);
    expect_bytes("weights, the last row", back, last);

    // ---------------- activation buffers: independent of each other ----------------
    rnd(2048, da); rnd(2048, db);
    b.write(REGION_ACT_A, 0, da);
    b.write(REGION_ACT_B, 0, db);
    b.read(REGION_ACT_A, 0, 2048, back); expect_bytes("buffer A", back, da);
    b.read(REGION_ACT_B, 0, 2048, back); expect_bytes("buffer B", back, db);
    b.read(REGION_WEIGHTS, 32'h1FFF8, 8, back);
    expect_bytes("weights after the buffers were written", back, last);

    // ---------------- staging: write-only, in its own memory ----------------
    rnd(2048, d);
    b.write(REGION_STAGE, 0, d);
    b.read(REGION_ACT_A, 0, 2048, back); expect_bytes("buffer A after staging was written", back, da);

    // ---------------- parameters, program, bit buffers ----------------
    words = {};
    repeat (512) words.push_back(int'($urandom));
    b.write_words(REGION_PARAMS, 0, words);
    b.read_words(REGION_PARAMS, 0, 512, w);
    if (w != words) begin b.errors++; $error("parameters differ after read-back"); end
    rnd(512, d);
    b.write(REGION_PROGRAM, 0, d);
    b.read(REGION_PROGRAM, 0, 512, back); expect_bytes("program", back, d);
    rnd(256, d);                                           // both bit buffers, whole rows
    b.write(REGION_BITS, 0, d);
    b.read(REGION_BITS, 0, 256, back); expect_bytes("bit buffers", back, d);
    rnd(8, one);                                           // one row in the middle of buffer 1
    b.write(REGION_BITS, 128 + 8 * 5, one);
    for (int i = 0; i < 8; i++) d[128 + 8 * 5 + i] = one[i];
    b.read(REGION_BITS, 0, 256, back); expect_bytes("bit buffers after one row was rewritten", back, d);

    // ---------------- registers that count ----------------
    // Two reads of UPTIME a known time apart. Each is one whole word, captured with its first byte.
    b.read_reg(REG_UPTIME, v);
    b.read_reg(REG_UPTIME, v2);
    if (!(v2 > v && v2 - v < 32'd5000)) begin b.errors++; $error("UPTIME read twice: %0d then %0d", v, v2); end
    b.read_reg(REG_LINK_RX, v);
    b.read_reg(REG_LINK_TX, v2);
    if (v < 32'd9000 || v2 < 32'd9000) begin b.errors++; $error("LINK_RX = %0d, LINK_TX = %0d after about 10,000 bytes each way", v, v2); end
    b.read_reg(REG_LINK_FRAMES, v);
    // the count includes the frame that reads it
    if (v[31:16] != 0 || v[15:0] != b.frame_cnt) begin b.errors++; $error("LINK_FRAMES = 0x%08h, the chip counted %0d frames", v, b.frame_cnt); end
    b.read_reg(REG_RUNS, v);
    if (v !== 32'd0) begin b.errors++; $error("RUNS = %0d before any program", v); end

    // ---------------- CONTROL: the idle colour of the status light ----------------
    words = '{32'd5};
    b.write_words(REGION_REGS, REG_CONTROL, words);
    if (b.led_color !== 3'd5) begin b.errors++; $error("led_color = %0d after CONTROL was written with 5", b.led_color); end
    b.read_reg(REG_CONTROL, v);
    if (v !== 32'd5) begin b.errors++; $error("CONTROL reads 0x%08h", v); end

    if (b.err_cnt != 0) begin b.errors++; $error("%0d frames were refused", b.err_cnt); end
    $display("  %0d frames", b.frame_cnt);
    if (b.errors == 0) $display("TB_MEM PASS");
    else               $display("TB_MEM FAIL (%0d errors)", b.errors);
    $finish;
  end

  initial begin
    #2s;
    $display("TB_MEM FAIL (timeout)");
    $finish;
  end
endmodule
