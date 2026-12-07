// Model of the PC side of the link: an SPI master (mode 0, most significant bit first, no chip
// select, as the FT232H drives it) and helpers that build frames and read replies in contract
// version 2:
//
//   frame   A5 C3  cmd  len  payload[len]  crc
//   reply   5A     cmd  len  body[len]     crc
//
// `include this file inside a testbench module that imports orrery_pkg::* and declares
//   logic sck, mosi;   wire miso_line;
// The SPI clock is 3 MHz unless something else is asked for: SCK_HALF (half a period in ns) may be
// defined before the include, and +SCK_MHZ=<f> on the simulator's command line sets the rate of
// one run. The PC's software uses 5 MHz (host/orrery/ftdi.lua), and tools/regress.lua runs the
// link's testbench at that rate as well.
`ifndef SCK_HALF
  `define SCK_HALF 166.667
`endif
realtime sck_half = `SCK_HALF;
initial begin
  real f;
  if ($value$plusargs("SCK_MHZ=%f", f)) sck_half = 500.0 / f;
end

int unsigned gap_max_ns = 2000;        // the FT232H pauses between bytes now and then
int errors = 0;

task automatic spi_bits(input int n, input logic [31:0] v);  // raw bits, MSB of v[n-1:0] first
  for (int b = n - 1; b >= 0; b--) begin
    mosi = v[b];
    #(sck_half) sck = 1'b1;
    #(sck_half) sck = 1'b0;
  end
endtask

// Sends tx and returns what came back, byte for byte.
task automatic spi_xfer(input byte unsigned tx[$], output byte unsigned rx[$]);
  rx = {};
  foreach (tx[i]) begin
    byte unsigned r;
    for (int b = 7; b >= 0; b--) begin
      mosi = tx[i][b];
      #(sck_half);
      sck  = 1'b1;
      r[b] = miso_line;                 // sampled at the rising edge
      #(sck_half);
      sck  = 1'b0;
    end
    rx.push_back(r);
    if ($urandom_range(0, 3) == 0) #($urandom_range(0, gap_max_ns));
  end
endtask

function automatic byte unsigned crc_of(input byte unsigned cmd, input byte unsigned pl[$]);
  logic [7:0] c = crc8_next(crc8_next(LINK_CRC_INIT, cmd), 8'(pl.size()));
  foreach (pl[i]) c = crc8_next(c, pl[i]);
  return c;
endfunction

// Appends a frame and `filler` zero bytes, which clock the reply out.
function automatic void frame(input byte unsigned cmd, input byte unsigned pl[$], input int filler, inout byte unsigned s[$]);
  s.push_back(LINK_SYNC[15:8]); s.push_back(LINK_SYNC[7:0]); s.push_back(cmd); s.push_back(8'(pl.size()));
  foreach (pl[i]) s.push_back(pl[i]);
  s.push_back(crc_of(cmd, pl));
  repeat (filler) s.push_back(8'h00);
endfunction

// A frame with enough filler for a reply whose body has resp_body bytes.
function automatic void build(input byte unsigned cmd, input byte unsigned pl[$], input int resp_body, inout byte unsigned s[$]);
  int filler = (resp_body + 4) - pl.size() + 6;
  frame(cmd, pl, filler < 8 ? 8 : filler, s);
endfunction

function automatic int unsigned addr_of(input region_e region, input int unsigned offset);
  return (int'(region) << REGION_SHIFT) | offset;
endfunction

function automatic void build_write(input int unsigned addr, input byte unsigned data[$], inout byte unsigned s[$]);
  byte unsigned pl[$] = '{8'(addr), 8'(addr >> 8), 8'(addr >> 16)};
  foreach (data[i]) pl.push_back(data[i]);
  build(CMD_WRITE, pl, 0, s);
endfunction

function automatic void build_read(input int unsigned addr, input int count, inout byte unsigned s[$]);
  byte unsigned pl[$] = '{8'(addr), 8'(addr >> 8), 8'(addr >> 16), 8'(count)};
  build(CMD_READ, pl, count, s);
endfunction

// RUN with `wait_bytes` of filler: the reply comes when the program halts.
function automatic void build_run(input int pc, input int flags, input int wait_bytes, inout byte unsigned s[$]);
  byte unsigned pl[$] = '{8'(pc), 8'(flags)};
  frame(CMD_RUN, pl, 16 + wait_bytes, s);
endfunction

// Reads the next reply at or after index p. Returns 0 if there is none; crc_ok tells whether its
// checksum matched.
function automatic bit parse(input byte unsigned rx[$], inout int p,
                             output byte unsigned rcmd, output byte unsigned body[$], output bit crc_ok);
  logic [7:0] c;
  int len;
  body = {};
  crc_ok = 0;
  while (p < rx.size() && rx[p] != LINK_MARKER) p++;
  if (p + 3 >= rx.size()) return 0;
  rcmd = rx[p + 1];
  len  = rx[p + 2];
  if (p + 3 + len >= rx.size()) return 0;
  c = crc8_next(crc8_next(LINK_CRC_INIT, rcmd), 8'(len));
  for (int k = 0; k < len; k++) begin
    body.push_back(rx[p + 3 + k]);
    c = crc8_next(c, rx[p + 3 + k]);
  end
  crc_ok = (c == rx[p + 3 + len]);
  if (!crc_ok) begin                        // show what arrived: the first bytes of the reply and both checksums
    string t = "";
    for (int k = 0; k < 4 + len && k < 12; k++) t = {t, $sformatf(" %02h", rx[p + k])};
    $display("  reply with a wrong checksum:%s%s; checksum received %02h, computed %02h", t, (4 + len > 12) ? " ..." : "", rx[p + 3 + len], c);
  end
  p = p + 4 + len;
  return 1;
endfunction

task automatic expect_reply(input string what, input byte unsigned rx[$], inout int p,
                            input byte unsigned ecmd, input byte unsigned ebody[$]);
  byte unsigned rcmd, body[$];
  bit crc_ok;
  if (!parse(rx, p, rcmd, body, crc_ok)) begin
    errors++; $error("%s: no reply found", what); return;
  end
  if (!crc_ok) begin errors++; $error("%s: the reply's CRC is wrong", what); end
  if (rcmd !== ecmd) begin
    errors++;
    if (rcmd == CMD_ERR && body.size() == 1) $error("%s: ERR %0d, expected a reply 0x%02h", what, body[0], ecmd);
    else $error("%s: cmd 0x%02h, expected 0x%02h", what, rcmd, ecmd);
  end else if (body.size() != ebody.size()) begin
    errors++; $error("%s: body of %0d bytes, expected %0d", what, body.size(), ebody.size());
  end else foreach (ebody[i]) if (body[i] !== ebody[i]) begin
    errors++; $error("%s: body[%0d] = 0x%02h, expected 0x%02h", what, i, body[i], ebody[i]); break;
  end
endtask

task automatic expect_err(input string what, input byte unsigned rx[$], inout int p, input err_e code);
  byte unsigned ebody[$] = '{8'(code)};
  expect_reply(what, rx, p, CMD_ERR, ebody);
endtask

// little-endian 32-bit word from a byte queue
function automatic int unsigned le32(input byte unsigned b[$], input int at);
  return {b[at + 3], b[at + 2], b[at + 1], b[at]};
endfunction
