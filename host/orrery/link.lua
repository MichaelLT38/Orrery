-- Host link, contract version 2. Every number in the protocol comes from spec/orrery.lua, the
-- same file the SystemVerilog package is generated from.
--
--   frame (PC to FPGA):   A5 C3  cmd  len  payload[len]  crc
--   reply (FPGA to PC):   5A     cmd  len  body[len]     crc
--
-- SPI is full duplex: a reply comes back while the PC keeps sending. After a frame the PC sends
-- filler bytes (zeros) so that the reply can arrive. Many frames go out in one USB transfer, and
-- the replies are picked out of the received bytes in order. A RUN is answered when its program
-- halts, so its reply follows the replies of frames that were sent after it.
local bit  = require 'bit'
local spec = require 'spec.orrery'
local char = string.char

local M = { spec = spec }

M.CMD, M.ERR_NAME = {}, {}
for _, c in ipairs(spec.commands) do M.CMD[c.name] = c.code end
for _, e in ipairs(spec.errors) do M.ERR_NAME[e.code] = e.name end
local SYNC, MARKER = char(spec.link.sync[1], spec.link.sync[2]), spec.link.marker

M.addr = spec.addr                              -- M.addr('ACT_A', 100)

local function le24(a) return char(a % 256, math.floor(a / 256) % 256, math.floor(a / 65536) % 256) end

-- One frame followed by `filler` zero bytes.
function M.frame(cmd, payload, filler)
  payload = payload or ''
  local body = char(cmd, #payload) .. payload
  return SYNC .. body .. char(spec.crc8(body)) .. string.rep('\0', filler or 0)
end

-- Filler for a reply whose body has `n` bytes. The reply starts after the frame's last byte and
-- the chip needs a few byte times to produce it.
local function reply_filler(n) return n + 4 + 8 end

-- Filler bytes that last at least `clocks` FPGA clocks. The oscillator may be 10 % slow.
function M.filler_for(clocks, sck_hz)
  return math.ceil(clocks * (sck_hz or 5e6) / (8 * 21.6e6)) + 8
end

-- Frames that write `data` to a region from `offset`: up to 252 bytes each. Returns the frames
-- as a list (each is acknowledged by one empty reply).
function M.write_frames(region, offset, data)
  local t, base = {}, spec.addr(region, offset)
  for o = 1, #data, 252 do
    t[#t + 1] = M.frame(M.CMD.WRITE, le24(base + o - 1) .. data:sub(o, o + 251), reply_filler(0))
  end
  return t
end

function M.read_frame(region, offset, count)       -- count 1..255
  return M.frame(M.CMD.READ, le24(spec.addr(region, offset)) .. char(count), reply_filler(count))
end

-- RUN from instruction `pc`. flags: bit 0 is the staging bank. No filler is added: the caller
-- decides how the time until the reply is spent.
function M.run_frame(pc, flags)
  return M.frame(M.CMD.RUN, char(pc, flags or 0))
end

-- The next reply at or after position `pos` (1-based). Returns cmd, body, the position after
-- it, and whether its CRC matched; or nil if there is none.
function M.next_reply(rx, pos)
  local i = rx:find(char(MARKER), pos, true)
  if not i or i + 3 > #rx then return nil end
  local len = rx:byte(i + 2)
  if i + 3 + len > #rx then return nil end
  local ok = spec.crc8(rx:sub(i + 1, i + 2 + len)) == rx:byte(i + 3 + len)
  return rx:byte(i + 1), rx:sub(i + 3, i + 2 + len), i + 4 + len, ok
end

-- The next reply, which must be `want` (a command code). Raises an error that names what the
-- chip answered. Returns the body and the position after the reply.
function M.expect(rx, pos, want, what)
  local cmd, body, nxt, ok = M.next_reply(rx, pos)
  what = what or 'frame'
  if not cmd then error('no reply from the FPGA to ' .. what, 0) end
  if not ok then error('a reply with a wrong checksum arrived for ' .. what, 0) end
  if cmd == M.CMD.ERR then
    error(string.format('the FPGA refused %s: ERR %s', what, M.ERR_NAME[body:byte(1)] or tostring(body:byte(1))), 0)
  end
  if cmd ~= want then error(string.format('reply 0x%02X to %s, expected 0x%02X', cmd, what, want), 0) end
  return body, nxt
end

function M.u32le(s, o) local a, b, c, d = s:byte(o, o + 3); return ((d * 256 + c) * 256 + b) * 256 + a end
function M.i32le(s, o) local v = M.u32le(s, o); return v >= 2147483648 and v - 4294967296 or v end
function M.i8(b) return b >= 128 and b - 256 or b end

-- Writes `data` in one transfer and checks every acknowledgement. A frame that was damaged on
-- the wire (ERR CRC, or a reply that did not arrive intact) is sent again, up to three times.
function M.write(dev, region, offset, data)
  local frames = M.write_frames(region, offset, data)
  local rx, pos = dev:spi(table.concat(frames)), 1
  for k, f in ipairs(frames) do
    local cmd, body, nxt, ok = M.next_reply(rx, pos)
    local damaged = (not cmd) or (not ok) or (cmd == M.CMD.ERR and body:byte(1) == spec.find(spec.errors, 'CRC').code)
    if damaged then
      local done = false
      for _ = 1, 3 do
        local c2, b2, _, ok2 = M.next_reply(dev:spi(f), 1)
        if c2 == M.CMD.WRITE and ok2 then done = true break end
        if c2 == M.CMD.ERR and ok2 and b2:byte(1) ~= spec.find(spec.errors, 'CRC').code then
          error(string.format('the FPGA refused a write to %s: ERR %s', region, M.ERR_NAME[b2:byte(1)] or '?'), 0)
        end
      end
      if not done then error(string.format('write to %s: frame %d failed four times', region, k), 0) end
      if cmd then pos = nxt end
    else
      local _, n2 = M.expect(rx, pos, M.CMD.WRITE, 'a write to ' .. region)
      pos = n2
    end
  end
end

-- Reads `count` bytes of a region in one transfer.
function M.read(dev, region, offset, count)
  local t, sizes = {}, {}
  for o = 0, count - 1, 255 do
    local n = math.min(255, count - o)
    t[#t + 1] = M.read_frame(region, offset + o, n); sizes[#sizes + 1] = n
  end
  local rx, pos, out = dev:spi(table.concat(t)), 1, {}
  for _, n in ipairs(sizes) do
    local body, nxt = M.expect(rx, pos, M.CMD.READ, 'a read of ' .. region)
    if #body ~= n then error('a read of ' .. region .. ' returned ' .. #body .. ' bytes, expected ' .. n, 0) end
    out[#out + 1] = body; pos = nxt
  end
  return table.concat(out)
end

-- Runs the program at `pc` and waits for its reply. est_clocks is an upper estimate of the run
-- time in FPGA clocks. Returns RESULT and CYCLES.
function M.run(dev, pc, flags, est_clocks)
  local rx = dev:spi(M.run_frame(pc, flags) .. string.rep('\0', M.filler_for(est_clocks, dev:sck_hz()) + reply_filler(8)))
  local body = M.expect(rx, 1, M.CMD.RUN, 'RUN')
  return M.u32le(body, 1), M.u32le(body, 5)
end

-- ---------------- registers ----------------
-- All registers, decoded with the definitions of the contract: r.UPTIME is a number, and a
-- register with fields is a table (r.CAPS.matvec, r.STATUS.running, ...) with the raw value in
-- .raw. Single-bit fields are booleans.
function M.regs(dev)
  local last = 0
  for _, r in ipairs(spec.registers) do last = math.max(last, r.offset) end
  local bytes = M.read(dev, 'REGS', 0, last + 4)
  local out = {}
  for _, r in ipairs(spec.registers) do
    local v = M.u32le(bytes, r.offset + 1)
    if r.fields then
      local t = { raw = v }
      for _, f in ipairs(r.fields) do
        local width = f.bits[1] - f.bits[2] + 1
        local x = math.floor(v / 2 ^ f.bits[2]) % 2 ^ width
        if width == 1 then t[f.name] = (x == 1) else t[f.name] = x end
      end
      out[r.name] = t
    else
      out[r.name] = v
    end
  end
  return out
end

-- The registers if an Orrery bitstream of this contract answers, or nil and the reason.
function M.identify(dev)
  local ok, r = pcall(M.regs, dev)
  if not ok then return nil, r end
  if r.ID ~= spec.find(spec.registers, 'ID').value then return nil, string.format('ID register reads 0x%08X', r.ID) end
  if r.VERSION.major ~= spec.version.major then
    return nil, string.format('the bitstream implements contract version %d.%d, this software version %d.%d',
                              r.VERSION.major, r.VERSION.minor, spec.version.major, spec.version.minor)
  end
  return r
end

-- Which design a CAPS register describes: 'lutnet', 'cnn', 'bnn' or 'int8'.
function M.design(caps)
  if caps.lutnet then return 'lutnet' end
  if caps.conv then return 'cnn' end
  if caps.bnn then return 'bnn' end
  if caps.matvec then return 'int8' end
  return nil
end

return M
