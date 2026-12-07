// Link tasks for the testbenches that drive a whole bitstream through its pins (tb/post).
// The including module declares `sck`, `mosi` and `miso_line`, and includes "spi_host.svh" first.
//
//   write(region, offset, data)          WRITE frames of at most 252 bytes, each reply checked
//   read(region, offset, n, data)        one READ frame
//   run(pc, est_clocks, result, cycles)  RUN, with idle bytes for about est_clocks of computing;
//                                        an optional fifth argument names the staging bank
//   push_ins(prog, opcode, operands)     appends one 16-byte instruction to a program
//   power_run(pc, clocks, bank)          with +VCD=<file>: runs the program once more and dumps
//                                        the device under test while it computes

task automatic write(region_e region, int unsigned offset, byte unsigned data[$]);
  byte unsigned s[$], rx[$], none[$];
  int n = 0, p = 0;
  for (int o = 0; o < data.size(); o += 252) begin
    byte unsigned part[$];
    for (int i = o; i < data.size() && i < o + 252; i++) part.push_back(data[i]);
    build_write(addr_of(region, offset + o), part, s); n++;
  end
  spi_xfer(s, rx);
  repeat (n) expect_reply($sformatf("WRITE to region %0d", region), rx, p, CMD_WRITE, none);
endtask

task automatic read(region_e region, int unsigned offset, int n, output byte unsigned data[$]);
  byte unsigned s[$], rx[$], rcmd, body[$];
  bit crc_ok;
  int p = 0;
  data = {};
  build_read(addr_of(region, offset), n, s); spi_xfer(s, rx);
  if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_READ || !crc_ok) begin errors++; $error("READ of region %0d: no valid reply", region); return; end
  data = body;
endtask

task automatic run(int pc, int est_clocks, output logic [31:0] result, output logic [31:0] cycles, input int bank = 0);
  byte unsigned s[$], rx[$], rcmd, body[$];
  bit crc_ok;
  int p = 0;
  result = 'x; cycles = 'x;
  build_run(pc, bank, est_clocks / 60 + 8, s); spi_xfer(s, rx);
  if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_RUN || !crc_ok) begin errors++; $error("RUN: no valid reply"); return; end
  result = le32(body, 0); cycles = le32(body, 4);
endtask

// The switching activity of one program, for the power estimate (tools/power.tcl). The RUN frame
// is sent, then every net of the device under test is dumped to the file named by +VCD for
// `clocks` clock periods (rounded up to whole SPI bytes), which is the time the program takes.
// The PC keeps its clock running meanwhile, as it does on the board. Without +VCD nothing happens.
task automatic power_run(int pc, int clocks, input int bank = 0);
  byte unsigned s[$], f[$], rx[$], rx2[$], pl[$], rcmd, body[$];
  string file;
  bit crc_ok;
  int p = 0;
  if (!$value$plusargs("VCD=%s", file)) return;
  pl = '{8'(pc), 8'(bank)};
  frame(CMD_RUN, pl, 0, s);
  spi_xfer(s, rx);
  $dumpfile(file);
  $dumpvars(0, dut);
  repeat (clocks / 64 + 1) f.push_back(8'h00);          // one SPI byte lasts 64 clocks of 24 MHz
  spi_xfer(f, rx);
  $dumpoff;
  f = {}; repeat (24) f.push_back(8'h00);
  spi_xfer(f, rx2);
  foreach (rx2[i]) rx.push_back(rx2[i]);
  if (!parse(rx, p, rcmd, body, crc_ok) || rcmd != CMD_RUN || !crc_ok) begin errors++; $error("RUN for the power estimate: no valid reply"); end
  else $display("  switching activity of %0d clocks written to %s", clocks, file);
endtask

function automatic void push_ins(ref byte unsigned prog[$], input opcode_e opcode, input logic [OPERAND_BITS-1:0] operands);
  prog.push_back(opcode);
  for (int k = 0; k < 11; k++) prog.push_back(operands[8*k +: 8]);
  repeat (4) prog.push_back(8'h00);
endfunction
