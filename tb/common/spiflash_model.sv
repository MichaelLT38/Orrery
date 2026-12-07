`timescale 1ns/1ps
// Behavioural SPI NOR flash (W25Q32JV subset) for simulation.
// Commands: 0xAB (release from power-down: accepted, ignored), 0x03 (READ DATA, 24-bit
// address, continuous read). Mode 0: samples MOSI on SCK rising edges, shifts data out
// on falling edges. Unwritten bytes read as 0xFF. Preload with `mem[addr] = byte;`.
module spiflash_model (
  input  logic sck,
  input  logic cs_n,
  input  logic mosi,
  output logic miso
);
  byte unsigned mem [int];

  logic [7:0]  cmd;
  logic [23:0] addr;
  int          nbits;
  bit          data_phase;
  logic [7:0]  cur;
  int          bitidx;

  initial miso = 1'bz;

  always @(negedge cs_n) begin
    nbits      = 0;
    data_phase = 0;
    bitidx     = -1;
  end
  always @(posedge cs_n) miso = 1'bz;

  always @(posedge sck) if (!cs_n && !data_phase) begin
    if (nbits < 8)       cmd  = {cmd[6:0], mosi};
    else if (nbits < 32) addr = {addr[22:0], mosi};
    nbits++;
    if (nbits == 32 && cmd == 8'h03) data_phase = 1;
  end

  always @(negedge sck) if (!cs_n && data_phase) begin
    if (bitidx < 0) begin
      cur    = mem.exists(int'(addr)) ? mem[int'(addr)] : 8'hFF;
      addr   = addr + 1;
      bitidx = 7;
    end
    miso <= #5 cur[bitidx];          // tV: output valid shortly after the falling edge
    bitidx--;
  end
endmodule
