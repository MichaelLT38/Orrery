-- Writes a bitstream to a Fomu through its boot loader, Foboot, with the USB Device Firmware
-- Upgrade protocol (DFU 1.1), and starts it. Foboot writes the bitstream to the flash from
-- offset 0x40000, after its own. An empty block ends the download; Foboot then passes through
-- its manifestation states as the PC asks for the status, and in the last of them it starts the
-- design (foboot sw/src/dfu.c), so the device leaves the bus while the PC is still asking.
--
--   local dfu = require 'orrery.dfu'
--   dfu.present()                       -> true if a Fomu waits in its boot loader
--   dfu.write(bitstream, log)           -> writes and starts the design; log(text) reports progress
--
-- Foboot has the WinUSB driver on Windows (installed once, with Zadig, as the Fomu documentation
-- describes), and the module talks to it through WinUSB (orrery/usbwin.lua).
--
-- Foboot starts what it finds at 0x40000 as a bitstream only if one of the first 32 words there
-- is the iCE40 synchronisation word 7E AA 99 7E, at a byte offset that is a multiple of 4.
-- Otherwise it jumps into it as a program of its RISC-V processor (foboot sw/src/main.c,
-- reboot()). Radiant writes a comment of about 70 bytes before the synchronisation word, so the
-- word does not fall on a word boundary. M.image() replaces the comment by an empty one; the
-- FPGA ignores every byte before the synchronisation word.
local usb = require 'orrery.usbwin'
local ffi = require 'ffi'

local M = {}
M.VID, M.PID = 0x1209, 0x5BF0
local DNLOAD, GETSTATUS, CLRSTATUS, DETACH = 1, 3, 4, 0
local OUT, IN = 0x21, 0xA1                          -- class requests to an interface
local STATE = { [2] = 'dfuIDLE', [3] = 'dfuDNLOAD-SYNC', [4] = 'dfuDNBUSY', [5] = 'dfuDNLOAD-IDLE', [6] = 'dfuMANIFEST-SYNC',
                [7] = 'dfuMANIFEST', [8] = 'dfuMANIFEST-WAIT-RESET', [9] = 'dfuUPLOAD-IDLE', [10] = 'dfuERROR' }

ffi.cdef [[ void Sleep(unsigned long ms); ]]

local SYNC = '\126\170\153\126'
function M.image(bitstream)
  local i = bitstream:find(SYNC, 1, true)
  if not i then error('this is not an iCE40 bitstream (no synchronisation word)', 0) end
  return '\255\0\0\255' .. bitstream:sub(i)          -- an empty comment, then the word at offset 4
end

local function open()
  local h, why = usb.open_winusb(M.VID, M.PID)
  if not h then error('no Fomu waits in its boot loader: ' .. why .. '. Plug the Fomu in again.', 0) end
  return h
end

function M.present()
  local h = usb.open_winusb(M.VID, M.PID)
  if h then h:close() return true end
  return false
end

-- The interface number and the block size, from the DFU interface of the configuration descriptor
local function dfu_interface(h)
  local head = assert(h:descriptor(2, 0, 9), 'cannot read the configuration descriptor')
  local cfg = h:descriptor(2, 0, head:byte(3) + 256 * head:byte(4))
  local i, iface, size = 1, nil, nil
  while i <= #cfg and cfg:byte(i) > 0 do
    local len, typ = cfg:byte(i), cfg:byte(i + 1)
    if typ == 4 and cfg:byte(i + 5) == 0xFE and cfg:byte(i + 6) == 0x01 then iface = cfg:byte(i + 2) end   -- application specific, DFU
    if typ == 0x21 then size = cfg:byte(i + 5) + 256 * cfg:byte(i + 6) end
    i = i + len
  end
  if not iface or not size then error('the device in the boot loader has no DFU interface', 0) end
  return iface, size
end

-- GETSTATUS. While Foboot erases a sector of its flash it may not answer for a moment, so a
-- failed request is tried again for up to two seconds.
local function status(h, iface)
  local s, err
  for _ = 1, 100 do
    s, err = h:control(IN, GETSTATUS, 0, iface, 6)
    if s and #s >= 6 then return s:byte(1), s:byte(2) + 256 * s:byte(3) + 65536 * s:byte(4), s:byte(5) end
    ffi.C.Sleep(20)
  end
  error('DFU GETSTATUS failed (error ' .. tostring(err) .. ')', 0)
end

-- Waits until the device has finished the last request; returns its state.
local function settle(h, iface, what)
  for _ = 1, 2000 do
    local st, poll, state = status(h, iface)
    if st ~= 0 then error(string.format('DFU %s: the boot loader reports status %d in state %s', what, st, STATE[state] or state), 0) end
    if state ~= 3 and state ~= 4 and state ~= 7 then return state end
    ffi.C.Sleep(math.max(poll, 1))
  end
  error('DFU ' .. what .. ': the boot loader did not finish', 0)
end

function M.write(bitstream, log)
  log = log or function() end
  bitstream = M.image(bitstream)
  local h = open()
  local ok, err = pcall(function()
    local iface, size = dfu_interface(h)
    local st, _, state = status(h, iface)
    if state == 10 or st ~= 0 then h:control(OUT, CLRSTATUS, 0, iface, '') end
    local blocks = math.ceil(#bitstream / size)
    log(string.format('writing %d bytes to the Fomu in %d blocks', #bitstream, blocks))
    for b = 0, blocks - 1 do
      local chunk = bitstream:sub(b * size + 1, (b + 1) * size)
      if not h:control(OUT, DNLOAD, b, iface, chunk) then error('DFU DNLOAD of block ' .. b .. ' failed', 0) end
      settle(h, iface, 'block ' .. b)
    end
    -- an empty block ends the download; Foboot starts the design in its state
    -- dfuMANIFEST-WAIT-RESET, on the next status request
    h:control(OUT, DNLOAD, blocks, iface, '')
    log('the flash holds the design; starting it')
    for _ = 1, 20 do
      local s = h:control(IN, GETSTATUS, 0, iface, 6)
      if not s then return end                        -- the device has left the bus: it is starting the design
      ffi.C.Sleep(5)
    end
    -- still there: DETACH starts the design as well (dfu-util -e does this)
    h:control(OUT, DETACH, 0, iface, '')
  end)
  h:close()
  if not ok then error(err, 0) end
end

return M
