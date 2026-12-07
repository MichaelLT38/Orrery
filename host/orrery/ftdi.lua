-- FTDI layer: the FT232H on the UPduino, driven through FTDI's D2XX driver (ftd2xx.dll) with
-- LuaJIT's FFI. The FT232H runs in MPSSE mode, which turns its ADBUS pins into an SPI master
-- plus a few general-purpose pins.
--
--   ADBUS0  SCK        out
--   ADBUS1  MOSI       out
--   ADBUS2  MISO       in
--   ADBUS4  flash CS#  out (keep high while talking to the FPGA)
--   ADBUS6  CDONE      in  (high once the FPGA has configured)
--   ADBUS7  CRESET_N   out when driven low: holds the FPGA in reset so it lets go of the SPI pins
--
-- Byte data is passed as Lua strings.
local ffi = require 'ffi'
local bit = require 'bit'

ffi.cdef[[
typedef unsigned long FT_STATUS;
typedef void*         FT_HANDLE;
FT_STATUS FT_CreateDeviceInfoList(unsigned long* n);
FT_STATUS FT_GetDeviceInfoDetail(unsigned long index, unsigned long* flags, unsigned long* type,
                                 unsigned long* id, unsigned long* loc, char* serial, char* desc, FT_HANDLE* h);
FT_STATUS FT_Open(int index, FT_HANDLE* h);
FT_STATUS FT_Close(FT_HANDLE h);
FT_STATUS FT_ResetDevice(FT_HANDLE h);
FT_STATUS FT_Purge(FT_HANDLE h, unsigned long mask);
FT_STATUS FT_SetUSBParameters(FT_HANDLE h, unsigned long in_size, unsigned long out_size);
FT_STATUS FT_SetLatencyTimer(FT_HANDLE h, unsigned char ms);
FT_STATUS FT_SetTimeouts(FT_HANDLE h, unsigned long read_ms, unsigned long write_ms);
FT_STATUS FT_SetBitMode(FT_HANDLE h, unsigned char mask, unsigned char mode);
FT_STATUS FT_Write(FT_HANDLE h, const void* buf, unsigned long n, unsigned long* written);
FT_STATUS FT_Read(FT_HANDLE h, void* buf, unsigned long n, unsigned long* got);
void      Sleep(unsigned long ms);
int       QueryPerformanceCounter(int64_t* count);
int       QueryPerformanceFrequency(int64_t* per_second);
]]

local M = {}

M.FT232H_TYPE = 8                    -- FT_DEVICE_232H
M.FT232H_ID   = 0x04036014           -- vendor 0403, product 6014

-- MPSSE opcodes used here
local OP = {
  SPI_XFER   = 0x31,   -- bytes out on the falling edge, in on the rising edge, MSB first (SPI mode 0)
  SPI_OUT    = 0x11,   -- bytes out only
  SPI_IN     = 0x20,   -- bytes in only
  SET_LOW    = 0x80,   -- set ADBUS value and direction
  GET_LOW    = 0x81,   -- read ADBUS
  LOOP_OFF   = 0x85,
  SET_DIV    = 0x86,   -- SCK = 60 MHz / (2 * (1 + divisor))
  FLUSH      = 0x87,   -- send the reply bytes to the PC now
  DIV5_OFF   = 0x8A,   -- use the 60 MHz base clock
  ADAPT_OFF  = 0x97,
  PHASE3_OFF = 0x8D,
}
M.OP = OP

local d2xx
local function lib()
  if not d2xx then
    local ok, l = pcall(ffi.load, 'ftd2xx')
    if not ok then
      error('the FTDI driver (ftd2xx.dll) is not installed. Plug the board in and let Windows install it, ' ..
            'or install the D2XX driver from ftdichip.com.', 0)
    end
    d2xx = l
  end
  return d2xx
end

local function check(status, what)
  if status ~= 0 then error(string.format('%s failed (FT_STATUS %d)', what, tonumber(status)), 0) end
end

function M.sleep(ms) ffi.C.Sleep(ms) end
-- milliseconds since an arbitrary start, with sub-millisecond resolution
local qpc, qpf = ffi.new('int64_t[1]'), ffi.new('int64_t[1]')
ffi.C.QueryPerformanceFrequency(qpf)
function M.now_ms() ffi.C.QueryPerformanceCounter(qpc); return tonumber(qpc[0]) * 1000 / tonumber(qpf[0]) end

-- Every FTDI device on this PC. A device that another program has open reports blank details.
function M.list()
  local n = ffi.new('unsigned long[1]')
  check(lib().FT_CreateDeviceInfoList(n), 'FT_CreateDeviceInfoList')
  local out = {}
  for i = 0, tonumber(n[0]) - 1 do
    local flags, ty, id, loc = ffi.new('unsigned long[1]'), ffi.new('unsigned long[1]'), ffi.new('unsigned long[1]'), ffi.new('unsigned long[1]')
    local serial, desc, h = ffi.new('char[16]'), ffi.new('char[64]'), ffi.new('FT_HANDLE[1]')
    lib().FT_GetDeviceInfoDetail(i, flags, ty, id, loc, serial, desc, h)
    out[#out + 1] = { index = i, type = tonumber(ty[0]), id = tonumber(id[0]), location = tonumber(loc[0]),
                      serial = ffi.string(serial), description = ffi.string(desc),
                      in_use = bit.band(tonumber(flags[0]), 1) ~= 0 }
  end
  return out
end

-- Chooses the UPduino among the attached FTDI devices. The board's FT232H has no serial number,
-- so it is recognised by its description ("UPduino v3.0") or, failing that, by being the only
-- FT232H. `index` forces a choice.
function M.find(index)
  local all = M.list()
  if #all == 0 then error('no FTDI device found: is the board plugged in?', 0) end
  if index then
    for _, d in ipairs(all) do if d.index == index then return d end end
    error('there is no FTDI device with index ' .. index, 0)
  end
  local named, h232 = {}, {}
  for _, d in ipairs(all) do
    if d.description:find('UPduino', 1, true) then named[#named + 1] = d end
    if d.type == M.FT232H_TYPE or d.id == M.FT232H_ID then h232[#h232 + 1] = d end
  end
  if #named == 1 then return named[1] end
  if #named == 0 and #h232 == 1 then return h232[1] end
  local busy = 0
  for _, d in ipairs(all) do if d.in_use then busy = busy + 1 end end
  if #named == 0 and #h232 == 0 and busy > 0 then
    error('the USB cable is in use by another program (the dashboard, or another tool)', 0)
  end
  local lines = {}
  for _, d in ipairs(all) do
    lines[#lines + 1] = string.format('  index %d: %s%s', d.index, d.description ~= '' and d.description or '(no description)', d.in_use and ' (in use)' or '')
  end
  error('cannot tell which FTDI device is the board; pass an index:\n' .. table.concat(lines, '\n'), 0)
end

local Dev = {}
Dev.__index = Dev

-- Opens the board in MPSSE mode.
--   opt.clock_div  SCK = 60 MHz / (2 * (1 + clock_div)); default 5 = 5 MHz
--   opt.value/dir  initial ADBUS pin values and directions; default: SCK, MOSI, CS# out, CS# high
--   opt.index      FTDI device index, if the board cannot be recognised automatically
function M.open(opt)
  opt = opt or {}
  local info = M.find(opt.index)
  if info.in_use then error('the USB cable is in use by another program (the dashboard, or another tool)', 0) end
  local hp = ffi.new('FT_HANDLE[1]')
  check(lib().FT_Open(info.index, hp), 'FT_Open')
  local self = setmetatable({ h = hp[0], info = info, value = opt.value or 0x10, dir = opt.dir or 0x13,
                              clock_div = opt.clock_div or 5 }, Dev)
  local ok, err = pcall(function()
    check(d2xx.FT_ResetDevice(self.h), 'FT_ResetDevice')
    check(d2xx.FT_SetUSBParameters(self.h, 65536, 65536), 'FT_SetUSBParameters')
    check(d2xx.FT_SetLatencyTimer(self.h, 2), 'FT_SetLatencyTimer')
    check(d2xx.FT_SetTimeouts(self.h, 3000, 3000), 'FT_SetTimeouts')
    check(d2xx.FT_SetBitMode(self.h, 0x00, 0x00), 'FT_SetBitMode (reset)')
    check(d2xx.FT_SetBitMode(self.h, 0x00, 0x02), 'FT_SetBitMode (MPSSE)')
    M.sleep(50)
    check(d2xx.FT_Purge(self.h, 3), 'FT_Purge')
    -- 0xAA is not an MPSSE command: the chip must answer "bad command" (0xFA) and echo it
    self:write('\xAA')
    local r = self:read(2)
    if r ~= '\xFA\xAA' then error('the FT232H did not enter MPSSE mode', 0) end
    self:write(string.char(OP.DIV5_OFF, OP.ADAPT_OFF, OP.PHASE3_OFF,
                           OP.SET_DIV, bit.band(self.clock_div, 0xFF), bit.rshift(self.clock_div, 8),
                           OP.LOOP_OFF, OP.SET_LOW, self.value, self.dir))
  end)
  if not ok then self:close(); error(err, 0) end
  return self
end

function Dev:sck_hz() return 60e6 / (2 * (1 + self.clock_div)) end

function Dev:write(s)
  local w = ffi.new('unsigned long[1]')
  check(d2xx.FT_Write(self.h, s, #s, w), 'FT_Write')
  if tonumber(w[0]) ~= #s then error('FT_Write sent only part of the data', 0) end
end

function Dev:read(n)
  local buf, got, t0 = ffi.new('uint8_t[?]', n), 0, M.now_ms()
  local g = ffi.new('unsigned long[1]')
  while got < n do
    check(d2xx.FT_Read(self.h, buf + got, n - got, g), 'FT_Read')
    got = got + tonumber(g[0])
    if got < n and M.now_ms() - t0 > 5000 then error(string.format('read timed out (%d of %d bytes)', got, n), 0) end
  end
  return ffi.string(buf, n)
end

-- Sets the ADBUS pins: `value` for the outputs, `dir` with a 1 for each output.
function Dev:set_pins(value, dir)
  self.value, self.dir = value, dir
  self:write(string.char(OP.SET_LOW, value, dir))
end

function Dev:get_pins()
  self:write(string.char(OP.GET_LOW, OP.FLUSH))
  return self:read(1):byte()
end

-- Full-duplex SPI: clocks `tx` out and returns the bytes that came back, the same number.
function Dev:spi(tx)
  local out = {}
  for off = 1, #tx, 65536 do
    local chunk = tx:sub(off, off + 65535)
    local n = #chunk - 1
    self:write(string.char(OP.SPI_XFER, bit.band(n, 0xFF), bit.rshift(n, 8)) .. chunk .. string.char(OP.FLUSH))
    out[#out + 1] = self:read(#chunk)
  end
  return table.concat(out)
end

-- Releases every pin and returns the chip to its normal mode.
function Dev:close()
  if not self.h then return end
  pcall(function() self:write(string.char(OP.SET_LOW, 0x10, 0x00)) end)
  d2xx.FT_SetBitMode(self.h, 0x00, 0x00)
  d2xx.FT_Close(self.h)
  self.h = nil
end

return M
