-- A Fomu PVT as the board at the other end of the link. The designs for the Fomu are USB serial
-- ports (CDC-ACM, the serial driver of Windows), and the link's frames travel as a byte stream
-- in both directions (rtl/link/stream_phy.sv).
--
--   local fomu = require 'orrery.fomu'
--   local dev = fomu.open()             -> the design's serial port, or nil and the reason
--   dev:spi(tx) -> rx                   -> what link.lua calls; see below
--   dev:sck_hz(); dev:close()
--   fomu.program(bitstream, log)        -> loads a design through Foboot and waits for its port
--
-- The link layer (link.lua, npu.lua) was written for SPI, which is full duplex: the PC sends a
-- frame and then zero bytes, "filler", while the reply comes back, and it gets as many bytes back
-- as it sent. Dev:spi accepts the same transfers. It picks the frames out of `tx`, sends them
-- without the filler, which a byte stream does not need, and reads until one reply per frame has
-- arrived. Every frame of the protocol is answered by exactly one reply, so the count of frames
-- says when the transfer is complete. The filler still sets how long to wait: a run whose filler
-- lasts 1 ms at the SPI clock may take that long on the Fomu too. The bytes returned are the
-- replies alone, which link.next_reply reads as it reads the SPI bytes.
--
-- Programming: a Fomu keeps its own boot loader, Foboot, at the start of its flash, and starts
-- it at power-on. Foboot takes a design over USB (orrery/dfu.lua) and starts it. A running
-- Orrery design returns to Foboot when the PC sets CONTROL.reboot (contract 2.1).
local ffi  = require 'ffi'
local usb  = require 'orrery.usbwin'
local dfu  = require 'orrery.dfu'
local link = require 'orrery.link'
local spec = require 'spec.orrery'

ffi.cdef [[ void Sleep(unsigned long ms); ]]

local M = {}
M.VID, M.PID = 0x1209, 0x0001            -- the designs' USB IDs (rtl/fomu/fomu_usb.sv)

local SYNC1, SYNC2 = spec.link.sync[1], spec.link.sync[2]
local MARKER = spec.link.marker
local SCK_HZ = 5e6                      -- the SPI clock the filler is counted in (UPduino, clock_div 5)

local qpf, qpc = ffi.new('int64_t[1]'), ffi.new('int64_t[1]')
pcall(ffi.cdef, [[ int QueryPerformanceFrequency(int64_t *f); int QueryPerformanceCounter(int64_t *c); ]])
ffi.C.QueryPerformanceFrequency(qpf)
local function now_ms() ffi.C.QueryPerformanceCounter(qpc); return tonumber(qpc[0]) * 1000 / tonumber(qpf[0]) end

local Dev = {}
Dev.__index = Dev

-- The serial port of a running design, or nil and the reason. Windows keeps the port name of
-- every Fomu that was plugged in before; the one that opens is the one that is present.
-- The port is drained first (quick = true skips this): a design answers every frame it has
-- received, also after a program on the PC gave up waiting, and those replies must not be taken
-- for the replies of the next transfer.
function M.open(quick)
  local names = usb.port_names(M.VID, M.PID)
  if #names == 0 then return nil, 'no Orrery design on a Fomu has been seen on this PC' end
  local why
  for _, name in ipairs(names) do
    local p, err = usb.open_port(name)
    if p then
      local dev = setmetatable({ port = p, name = name, board = 'fomu' }, Dev)
      if not quick then dev:drain() end
      return dev
    end
    why = err
  end
  return nil, 'no Orrery design on a Fomu answers (' .. tostring(why) .. ')'
end

-- True if a design's serial port is present.
function M.present()
  local dev = M.open(true)
  if dev then dev:close() return true end
  return false
end

-- Reads and drops what arrives until the port has been quiet for 60 ms.
function Dev:drain()
  self.port:timeouts(20)
  local quiet = 0
  while quiet < 3 do
    if #self.port:read_some() > 0 then quiet = 0 else quiet = quiet + 1 end
  end
end

function Dev:sck_hz() return SCK_HZ end

-- Splits a transfer into its frames, with the command of each, the length of the reply it
-- expects and the filler bytes that follow it, and counts all filler bytes. A zero byte outside a
-- frame is filler; anything else outside a frame is a mistake of the caller.
local CMD = link.CMD
local function frames_of(tx)
  local t, cmds, expect, after, filler, i, n = {}, {}, {}, {}, 0, 1, #tx
  while i <= n do
    local b = tx:byte(i)
    if b == SYNC1 and tx:byte(i + 1) == SYNC2 then
      local cmd, len = tx:byte(i + 2), tx:byte(i + 3)
      if not len or i + 4 + len > n then error('a frame is cut off at the end of the transfer', 0) end
      t[#t + 1] = tx:sub(i, i + 4 + len)
      cmds[#t], after[#t] = cmd, 0
      if cmd == CMD.ECHO then expect[#t] = 4 + len
      elseif cmd == CMD.READ then expect[#t] = 4 + tx:byte(i + 7)
      elseif cmd == CMD.RUN then expect[#t] = 12
      else expect[#t] = 5 end                    -- WRITE (4), or an ERR (5)
      i = i + 5 + len
    elseif b == 0 then
      filler, i = filler + 1, i + 1
      if #t > 0 then after[#t] = after[#t] + 1 end
    else
      error(string.format('byte 0x%02X outside a frame at position %d of the transfer', b, i), 0)
    end
  end
  return t, cmds, expect, after, filler
end

local WINDOW = 1536                     -- reply bytes that may be on their way at once
local PIECE  = 2048                     -- bytes per write to the port

-- Frames go out in pieces of up to 2 KB, and no more of them than leave 1.5 KB of replies on
-- their way. The design holds back a frame while it answers the one before (stream_phy), and the
-- PC must keep taking replies meanwhile: a piece of READ frames without that limit would ask for
-- 60 KB of replies while the PC is still writing.
--
-- The filler after a RUN lasts until the program has halted, so on SPI the frames after it reach
-- a chip that is idle again. Without filler they would arrive while the program runs, and the chip
-- refuses access to the memories a program uses (ERR BUSY). A RUN followed by filler is therefore
-- a barrier: nothing more is sent until every reply so far, the RUN's included, has arrived. A RUN
-- followed at once by another frame is meant to overlap with it (streaming into the staging
-- bank), and at most two RUNs are unanswered, one running and one in the chip's queue.
function Dev:spi(tx)
  local frames, cmds, expect, after, filler = frames_of(tx)
  if #frames == 0 then return '' end
  local p = self.port
  local sent, answered, inflight = 0, 0, 0
  local runs, barrier = 0, false                 -- RUNs not yet answered; a barrier is waiting
  local done, tail = {}, ''
  local function take(r)                         -- the complete replies move from tail to done
    tail = tail .. r
    local i = 1
    while i + 2 <= #tail do
      if tail:byte(i) ~= MARKER then
        error(string.format('byte 0x%02X where reply %d should start (before it: %s)', tail:byte(i), answered + 1,
          (tail:sub(math.max(1, i - 8), i - 1):gsub('.', function(c) return string.format('%02X ', c:byte()) end))), 0)
      end
      local nxt = i + 4 + tail:byte(i + 2)
      if nxt - 1 > #tail then break end
      answered = answered + 1
      inflight = inflight - (expect[answered] or 0)
      if tail:byte(i + 1) == CMD.RUN then runs = math.max(0, runs - 1) end
      i = nxt
    end
    if i > 1 then done[#done + 1] = tail:sub(1, i - 1); tail = tail:sub(i) end
    if barrier and answered >= sent then barrier = false end
  end
  -- The limit restarts whenever bytes arrive: the time the filler would have taken on the SPI
  -- link, plus the latency of USB.
  local limit, last = 300 + 1000 * filler * 8 / SCK_HZ, now_ms()
  while answered < #frames do
    local piece, size = {}, 0
    while sent < #frames and not barrier do
      local k = sent + 1
      if size > 0 and size + #frames[k] > PIECE then break end
      if inflight > 0 and inflight + expect[k] > WINDOW then break end
      if cmds[k] == CMD.RUN and runs >= 2 then break end
      piece[#piece + 1] = frames[k]; size = size + #frames[k]
      inflight = inflight + expect[k]; sent = k
      if cmds[k] == CMD.RUN then
        runs = runs + 1
        if after[k] > 0 then barrier = true end
      end
    end
    if size > 0 then p:write(table.concat(piece)) end
    p:timeouts(size > 0 and 1 or 20)
    local r = p:read_some()
    if #r > 0 then take(r); last = now_ms()
    elseif size == 0 and now_ms() - last > limit then
      break                                       -- the caller reports the missing reply
    end
  end
  return table.concat(done) .. tail
end

function Dev:close()
  if self.port then self.port:close(); self.port = nil end
end

-- Sets CONTROL.reboot. The design answers the write and starts Foboot about 11 ms later.
function M.reboot(dev)
  local control = spec.find(spec.registers, 'CONTROL')
  local v = 2 ^ spec.find(control.fields, 'reboot').bits[2]
  link.write(dev, 'REGS', control.offset, string.char(v, 0, 0, 0))
end

-- Waits up to `ms` for `cond()` to hold, testing every 50 ms.
local function wait_for(cond, ms)
  local t0 = now_ms()
  repeat
    if cond() then return true end
    ffi.C.Sleep(50)
  until now_ms() - t0 > ms
  return cond()
end

-- Loads a design (the .bin file Radiant writes) and waits until it answers on its serial port.
-- If a design is running, it is asked to return to Foboot first. log(text) reports progress.
function M.program(bitstream, log)
  log = log or function() end
  if not dfu.present() then
    local dev = M.open()
    if not dev then
      error('neither Foboot nor an Orrery design is on the USB: plug the Fomu in again, and it starts Foboot', 0)
    end
    log('asking the running design to start Foboot')
    pcall(M.reboot, dev)
    dev:close()
    if not wait_for(dfu.present, 5000) then
      error('the design did not return to Foboot when asked (a bitstream built without warm boot?): ' ..
            'plug the Fomu in again, and it starts Foboot', 0)
    end
  end
  dfu.write(bitstream, log)
  log('waiting for the design to appear as a serial port')
  if not wait_for(M.present, 8000) then error('the design did not appear as a serial port after loading', 0) end
end

return M
