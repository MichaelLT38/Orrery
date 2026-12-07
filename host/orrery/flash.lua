-- SPI flash programmer for the UPduino (W25Q32JV, 4 MB), through the FT232H.
--
-- The flash holds the FPGA's bitstream at address 0 and, for the default design, a model image at
-- 0x100000. While the flash is written the FPGA is held in reset (CRESET_N low), so it lets go of
-- the shared SPI pins. Every write is read back and compared.
local ftdi = require 'orrery.ftdi'
local bit  = require 'bit'
local char = string.char
local OP   = ftdi.OP

local M = {}

M.MODEL_OFFSET = require('spec.orrery').flash.base      -- where the boot loader looks for the model

-- ADBUS: SCK, MOSI, CS# and CRESET_N are outputs. CRESET_N stays low (FPGA in reset) throughout.
local DIR, CS_HIGH, CS_LOW = 0x93, 0x10, 0x00

local function addr3(a) return char(bit.band(bit.rshift(a, 16), 0xFF), bit.band(bit.rshift(a, 8), 0xFF), bit.band(a, 0xFF)) end

-- One flash command: CS# low, `out` bytes, optionally read `n_in` bytes, CS# high.
local function cmd(dev, out, n_in)
  local s = char(OP.SET_LOW, CS_LOW, DIR) ..
            char(OP.SPI_OUT, bit.band(#out - 1, 0xFF), bit.rshift(#out - 1, 8)) .. out
  if n_in and n_in > 0 then s = s .. char(OP.SPI_IN, bit.band(n_in - 1, 0xFF), bit.rshift(n_in - 1, 8)) end
  dev:write(s .. char(OP.SET_LOW, CS_HIGH, DIR, OP.FLUSH))
  if n_in and n_in > 0 then return dev:read(n_in) end
end

local function status(dev) return cmd(dev, '\x05', 1):byte() end

local function wait_ready(dev, timeout_ms, what)
  local t0 = ftdi.now_ms()
  while bit.band(status(dev), 0x01) ~= 0 do
    if ftdi.now_ms() - t0 > timeout_ms then error(what .. ' timed out', 0) end
  end
end

local function open(index)
  local dev = ftdi.open{ clock_div = 4, dir = DIR, value = CS_HIGH, index = index }   -- 6 MHz
  ftdi.sleep(20)
  cmd(dev, '\xAB')                       -- wake the flash from deep power-down (harmless otherwise)
  ftdi.sleep(1)
  return dev
end

local function check_chip(dev, log)
  local id = cmd(dev, '\x9F', 3)
  log(string.format('flash JEDEC ID: %02X %02X %02X', id:byte(1, 3)))
  if id:byte(1) ~= 0xEF then error('unexpected flash manufacturer (expected Winbond, 0xEF)', 0) end
  local sr = status(dev)
  if bit.band(sr, 0x7C) ~= 0 then
    error(string.format('the flash has block-protect bits set (status 0x%02X); not changing them automatically', sr), 0)
  end
end

local function read_range(dev, offset, n)
  local t = {}
  for a = 0, n - 1, 65536 do
    t[#t + 1] = cmd(dev, '\x03' .. addr3(offset + a), math.min(65536, n - a))
  end
  return table.concat(t)
end

-- Releases the pins so the FPGA configures from flash; returns the time until CDONE went high (ms).
local function release_and_wait(dev)
  dev:set_pins(CS_HIGH, 0x00)
  local t0 = ftdi.now_ms()
  while ftdi.now_ms() - t0 < 1000 do
    if bit.band(dev:get_pins(), 0x40) ~= 0 then return ftdi.now_ms() - t0 end
    ftdi.sleep(10)
  end
  error('the FPGA did not configure (CDONE stayed low for 1 s)', 0)
end

-- Reads `n` bytes of flash from `offset`. The FPGA restarts afterwards.
function M.read(offset, n, opt)
  opt = opt or {}
  local dev = open(opt.index)
  local ok, res = pcall(function()
    check_chip(dev, opt.log or function() end)
    local data = read_range(dev, offset, n)
    release_and_wait(dev)
    return data
  end)
  dev:close()
  if not ok then error(res, 0) end
  return res
end

-- Writes `data` at `offset` (a multiple of 64 KB), verifies it, and restarts the FPGA.
--   opt.log    function(line) for progress messages
--   opt.index  FTDI device index
-- Returns { bytes, blocks, cdone_ms, seconds }.
function M.write(data, offset, opt)
  opt = opt or {}
  offset = offset or 0
  local log = opt.log or function() end
  if offset % 65536 ~= 0 then error('the flash offset must be a multiple of 64 KB', 0) end
  if offset > 0 and offset < 0x20000 then error('that offset overlaps the bitstream (0..0x1FFFF)', 0) end
  local t0 = ftdi.now_ms()
  local dev = open(opt.index)
  local ok, res = pcall(function()
    check_chip(dev, log)
    local blocks = math.ceil(#data / 65536)
    for b = 0, blocks - 1 do
      cmd(dev, '\x06')                                    -- write enable
      cmd(dev, '\xD8' .. addr3(offset + b * 65536))       -- erase one 64 KB block
      wait_ready(dev, 3000, 'erasing block ' .. b)
    end
    log(string.format('erased %d x 64 KB', blocks))
    for a = 0, #data - 1, 256 do
      cmd(dev, '\x06')
      cmd(dev, '\x02' .. addr3(offset + a) .. data:sub(a + 1, a + 256))   -- program one 256-byte page
      wait_ready(dev, 50, 'programming the page at ' .. a)
    end
    log(string.format('programmed %d bytes', #data))
    local back = read_range(dev, offset, #data)
    if back ~= data then
      local first, bad = nil, 0
      for i = 1, #data do if back:byte(i) ~= data:byte(i) then bad = bad + 1; first = first or (i - 1) end end
      error(string.format('verify failed: %d bytes differ (first at %d)', bad, first), 0)
    end
    log('verify: every byte reads back correctly')
    local cdone = release_and_wait(dev)
    log(string.format('FPGA configured: CDONE high after about %d ms', cdone))
    return { bytes = #data, blocks = blocks, cdone_ms = cdone }
  end)
  dev:close()
  if not ok then error(res, 0) end
  res.seconds = (ftdi.now_ms() - t0) / 1000
  return res
end

return M
