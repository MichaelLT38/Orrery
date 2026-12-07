// Core bench: npu_core with a model of the PC on its link. A testbench instantiates this module
// with the parameters of a bitstream and uses its tasks to write and read regions, run
// programs and read the registers, all through the link as the PC does.
//
// The boot loader's flash pins are brought out for the testbench that needs them (tb_boot);
// the others leave BOOT off.
`timescale 1ns/1ps
module core_bench
  import orrery_pkg::*;
#(
  parameter bit HAS_BOOT   = 1'b0,
  parameter bit HAS_MATVEC = 1'b1,
  parameter bit HAS_BNN    = 1'b0,
  parameter bit HAS_CONV   = 1'b0,
  parameter bit HAS_DUAL   = 1'b0,
  parameter bit HAS_STAGE  = 1'b0,
  parameter int BOOT_WAIT  = 200
) (
  output logic boot_spi_sck,
  output logic boot_spi_mosi,
  output logic boot_spi_cs_n,
  input  logic boot_spi_miso
);
  logic clk = 1'b0, rst_n = 1'b0;
  logic sck = 1'b0, mosi = 1'b0;
  logic miso, miso_oe;
  logic [2:0]  led_color;
  logic [15:0] frame_cnt, err_cnt;
  logic [1:0]  led_state, boot_status;
  logic        boot_spi_active, boot_done;
  logic [11:0] boot_pass, boot_total;
  logic [7:0]  s_rx_data = '0, s_tx_data;                    // the byte stream of the Fomu: not used here
  logic        s_rx_valid = 1'b0, s_rx_ready, s_tx_valid, s_tx_ready = 1'b0, reboot;

  always #20.833 clk = ~clk;           // 24 MHz
  initial begin repeat (5) @(posedge clk); rst_n = 1'b1; end

  npu_core #(.HAS_BOOT(HAS_BOOT), .HAS_MATVEC(HAS_MATVEC), .HAS_BNN(HAS_BNN), .HAS_CONV(HAS_CONV),
             .HAS_DUAL(HAS_DUAL), .HAS_STAGE(HAS_STAGE), .BOOT_WAIT(BOOT_WAIT)) dut (.*);

  wire miso_line = miso_oe ? miso : 1'b1;   // the FT232H input has a pull-up

  `include "spi_host.svh"

  a_no_push_when_full: assert property (@(posedge clk) disable iff (!rst_n)
    dut.u_link.push |-> !dut.u_link.full) else $error("push into a full reply FIFO");
  // while a program runs the link may touch only the live regions
  a_live_regions_only: assert property (@(posedge clk) disable iff (!rst_n)
    (dut.seq_busy && dut.boot_done && dut.mem_req) |-> REGIONS_LIVE[dut.mem_addr[20:17]])
    else $error("the link accessed region %0d while a program was running", dut.mem_addr[20:17]);

  // ---------------- regions ----------------
  // Writes `data` in frames of up to 252 bytes and checks every acknowledgement.
  task automatic write(input region_e region, input int unsigned offset, input byte unsigned data[$]);
    byte unsigned s[$], rx[$], none[$];
    int n_frames = 0, p = 0;
    for (int o = 0; o < data.size(); o += 252) begin
      byte unsigned part[$];
      for (int i = o; i < data.size() && i < o + 252; i++) part.push_back(data[i]);
      build_write(addr_of(region, offset + o), part, s); n_frames++;
    end
    spi_xfer(s, rx);
    repeat (n_frames) expect_reply($sformatf("WRITE to region %0d", region), rx, p, CMD_WRITE, none);
  endtask

  task automatic read(input region_e region, input int unsigned offset, input int n, output byte unsigned data[$]);
    byte unsigned s[$], rx[$], rcmd, body[$];
    bit crc_ok;
    int p = 0;
    data = {};
    for (int o = 0; o < n; o += 255) build_read(addr_of(region, offset + o), (n - o) < 255 ? (n - o) : 255, s);
    spi_xfer(s, rx);
    for (int o = 0; o < n; o += 255) begin
      if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_READ || !crc_ok) begin
        errors++; $error("READ of region %0d at %0d: no valid reply", region, offset + o); return;
      end
      foreach (body[i]) data.push_back(body[i]);
    end
    if (data.size() != n) begin errors++; $error("READ of region %0d: %0d bytes, expected %0d", region, data.size(), n); end
  endtask

  // 32-bit words, little-endian
  task automatic write_words(input region_e region, input int unsigned index, input int words[$]);
    byte unsigned d[$];
    foreach (words[k]) for (int b = 0; b < 4; b++) d.push_back(8'(words[k] >> (8 * b)));
    write(region, 4 * index, d);
  endtask
  task automatic read_words(input region_e region, input int unsigned index, input int n, output int words[$]);
    byte unsigned d[$];
    words = {};
    read(region, 4 * index, 4 * n, d);
    for (int k = 0; k < n && 4 * k + 3 < d.size(); k++) words.push_back(int'(le32(d, 4 * k)));
  endtask

  // a file from disk into a region; returns its size (0 and an error if it cannot be read)
  task automatic write_file(input region_e region, input int unsigned offset, input string path, output int n);
    byte unsigned d[$];
    int fd = $fopen(path, "rb"), c;
    n = 0;
    if (!fd) begin errors++; $error("cannot open %s", path); return; end
    while (1) begin c = $fgetc(fd); if (c < 0) break; d.push_back(8'(c)); end
    $fclose(fd);
    n = d.size();
    write(region, offset, d);
  endtask

  // An integer from a model's manifest.txt ("key = value" per line). Stops the simulation if the
  // key is missing: a testbench must not run on a guessed number.
  function automatic int manifest(input string path, input string key);
    string k, eq, v;
    int fd = $fopen(path, "r");
    if (!fd) $fatal(1, "cannot open %s", path);
    while ($fscanf(fd, "%s %s %s", k, eq, v) == 3)
      if (k == key) begin $fclose(fd); return v.atoi(); end
    $fatal(1, "%s has no key %s", path, key);
  endfunction

  // ---------------- programs ----------------
  // One instruction: the opcode and the operand struct of orrery_pkg.
  function automatic void push_ins(ref byte unsigned prog[$], input opcode_e opcode, input logic [OPERAND_BITS-1:0] operands);
    prog.push_back(opcode);
    for (int k = 0; k < 11; k++) prog.push_back(operands[8*k +: 8]);
    repeat (4) prog.push_back(8'h00);
  endfunction

  // RUN, and filler until the reply. est_clocks is an upper estimate of the program's run time.
  task automatic run(input int pc, input int flags, input int est_clocks, output logic [31:0] result, output logic [31:0] cycles);
    byte unsigned s[$], rx[$], rcmd, body[$];
    bit crc_ok;
    int p = 0;
    result = 'x; cycles = 'x;
    build_run(pc, flags, est_clocks / 60 + 8, s);
    spi_xfer(s, rx);
    if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_RUN || !crc_ok || body.size() != 8) begin
      errors++; $error("RUN from %0d: no valid reply (reply 0x%02h, %0d bytes)", pc, rcmd, body.size()); return;
    end
    result = le32(body, 0);
    cycles = le32(body, 4);
  endtask

  // ---------------- registers ----------------
  task automatic read_reg(input int index, output logic [31:0] value);
    int w[$];
    read_words(REGION_REGS, index, 1, w);
    value = w.size() ? w[0] : 'x;
  endtask
endmodule
