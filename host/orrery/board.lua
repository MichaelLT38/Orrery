-- The board at the other end of the link: a UPduino 3.0, reached through the FTDI chip on the
-- board, or a Fomu PVT, which is a USB device itself (orrery/fomu.lua). Both carry the same FPGA,
-- an iCE40UP5K, in different packages, and each has its own bitstreams.
--
--   local board = require 'orrery.board'
--   board.present()                     -> { upduino = bool, fomu = bool }
--   board.find(kind)                    -> 'upduino', 'fomu', or nil and the reason
--   board.open(kind, opt)               -> a device for link.lua (dev.board says which board)
--   board.program(kind, data, log)      -> writes a bitstream and starts it
--   board.part(data)                    -> the package a bitstream was built for, from its header
--
-- A UPduino keeps its design in the flash chip and starts it at power-on. A Fomu keeps its own
-- boot loader, Foboot, at the start of its flash: it starts Foboot at power-on, and the PC loads
-- a design through it. So a Fomu has to be given its design again after it was unplugged.
local ftdi  = require 'orrery.ftdi'
local flash = require 'orrery.flash'
local fomu  = require 'orrery.fomu'
local dfu   = require 'orrery.dfu'

local M = {}

M.title = { upduino = 'UPduino 3.0', fomu = 'Fomu PVT' }
M.PART  = { upduino = 'iCE40UP5K-SG48', fomu = 'iCE40UP5K-UWG30' }

-- Which boards are attached. A Fomu counts if a design or Foboot is on the USB.
function M.present()
  local up, why = pcall(ftdi.find)
  return { upduino = up, fomu = fomu.present() or dfu.present(), why = not up and tostring(why) or nil }
end

-- Which board to use. `kind` forces one. Otherwise a UPduino, if one is attached, else a Fomu.
function M.find(kind)
  if kind then
    if not M.title[kind] then error('unknown board ' .. tostring(kind) .. ': upduino or fomu', 0) end
    return kind
  end
  local p = M.present()
  if p.upduino then return 'upduino' end
  if p.fomu then return 'fomu' end
  return nil, 'no board found: neither a UPduino (' .. tostring(p.why) .. ') nor a Fomu'
end

function M.open(kind, opt)
  opt = opt or {}
  if kind == 'fomu' then
    local dev, why = fomu.open()
    if not dev then
      if dfu.present() then why = 'the Fomu is in its boot loader, Foboot, and has no design: program one' end
      error(why, 0)
    end
    return dev
  end
  local dev = ftdi.open{ clock_div = opt.clock_div or 5, index = opt.index }
  dev.board = 'upduino'
  return dev
end

-- The package named in a bitstream's header ("Part: iCE40UP5K-SG48"), or nil.
function M.part(data)
  return data:sub(1, 200):match('Part: ([%w%-]+)')
end

-- Writes a bitstream and starts it. A bitstream for the other board is refused: its pins are not
-- this board's pins. log(text) reports progress. Returns the seconds it took.
function M.program(kind, data, log, opt)
  opt = opt or {}
  local part = M.part(data)
  if part and part ~= M.PART[kind] then
    error(string.format('this bitstream is for an %s, and the board is a %s (%s)', part, M.title[kind], M.PART[kind]), 0)
  end
  local t0 = ftdi.now_ms()
  if kind == 'fomu' then
    fomu.program(data, log)
  else
    flash.write(data, 0, { log = log, index = opt.index })
  end
  return (ftdi.now_ms() - t0) / 1000
end

return M
