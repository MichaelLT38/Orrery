-- Integer reference models in plain Lua (no Torch). Each one reads the exported model files of a
-- design and computes the same integers as the hardware, so a prediction can be checked for any
-- input, not only for the test images that have a golden file.
--
--   local ref = require 'orrery.refmodel'
--   local m = ref.load('int8', 'model/mlp')       -- 'int8', 'cnn', 'bnn' or 'lutnet'
--   local digit = m:predict(pixels)                -- pixels: const uint8_t* to 784 raw pixels (0..255)
--
-- File formats are those of the exporters (sw/lua). The arithmetic is section 5 of the contract
-- (docs/spec/v2-contract.md): a sum starts at its parameter word, which holds the bias and the
-- rounding constant; the sum is exact; the shift is arithmetic; the result saturates to -128..127;
-- the lowest index wins a tie.
--
-- After predict() the INT8 models keep every layer's values, for checks against the chip's
-- buffers and trace memory: m.h (hidden or pooled values), m.logits, and m.sum1 / m.sum2 (the
-- sums of the fully connected layers, as the trace memory holds them).
local ffi = require 'ffi'
local bit = require 'bit'
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local floor = math.floor

local M = {}

local function slurp(path)
  local f = assert(io.open(path, 'rb'), 'cannot read ' .. path)
  local s = f:read('*a'); f:close()
  return s
end

local function manifest(dir)
  local m = {}
  for line in slurp(dir .. '/manifest.txt'):gmatch('[^\r\n]+') do
    local k, v = line:match('^%s*([^=#]-)%s*=%s*(.-)%s*$')
    if k then m[k] = tonumber(v) or v end
  end
  return m
end

-- y = saturate(sum >> s), optional ReLU. floor() of an exact quotient is the arithmetic shift.
local function requant(sum, s, relu)
  local y = floor(sum / 2 ^ s)
  if y > 127 then y = 127 elseif y < -128 then y = -128 end
  if relu and y < 0 then y = 0 end
  return y
end

-- what a 16-bit accumulator would hold: the sum modulo 2^16, as a signed value
local function wrap16(acc)
  local v = acc % 65536
  return v >= 32768 and v - 65536 or v
end

local function argmax(v, n)                       -- strictly greater: the lowest index wins a tie
  local best = 0
  for k = 1, n - 1 do if v[k] > v[best] then best = k end end
  return best
end

local popcount8 = ffi.new('uint8_t[256]')
for v = 0, 255 do local c, x = 0, v; while x > 0 do c = c + band(x, 1); x = rshift(x, 1) end; popcount8[v] = c end

-- One fully connected layer on INT8 values. Weight rows hold 8 lanes; output o is lane o % 8 of
-- group o / 8, and its rows start at w_row + group * n_in. sums[o] receives the sum of output o.
local function fc_layer(W, w_row, n_in, n_out, x, P, param_base, shift, relu, y, sums, acc16)
  for o = 0, n_out - 1 do
    local p, sum = (w_row + floor(o / 8) * n_in) * 8 + o % 8, P[param_base + o]
    for i = 0, n_in - 1 do sum = sum + W[p + 8 * i] * x[i] end
    if acc16 then sum = wrap16(sum) end
    sums[o] = sum
    y[o] = requant(sum, shift, relu)
  end
end

-- ---------------- INT8 MLP ----------------
function M.int8(dir)
  local man = manifest(dir)
  local wbin, pbin = slurp(dir .. '/weights.bin'), slurp(dir .. '/params.bin')
  local m = { man = man, _keep = { wbin, pbin },
              W = ffi.cast('const int8_t*', wbin), P = ffi.cast('const int32_t*', pbin),
              x = ffi.new('int32_t[?]', man.l1_n_in), h = ffi.new('int32_t[?]', man.l1_n_out), logits = ffi.new('int32_t[?]', man.l2_n_out),
              sum1 = ffi.new('int32_t[?]', man.l1_n_out), sum2 = ffi.new('int32_t[?]', man.l2_n_out) }
  -- acc16 = true gives the "16-bit accumulators" variant
  function m:predict(pixels, acc16)
    for i = 0, man.l1_n_in - 1 do self.x[i] = rshift(pixels[i], 1) end
    fc_layer(self.W, man.l1_w_base, man.l1_n_in, man.l1_n_out, self.x, self.P, man.l1_param_base, man.l1_shift, man.l1_relu == 1, self.h, self.sum1, acc16)
    fc_layer(self.W, man.l2_w_base, man.l2_n_in, man.l2_n_out, self.h, self.P, man.l2_param_base, man.l2_shift, man.l2_relu == 1, self.logits, self.sum2, acc16)
    return argmax(self.logits, man.l2_n_out)
  end
  return m
end

-- ---------------- CNN: conv 3x3 (1 -> 8 channels) + ReLU + 2x2 max-pool + FC ----------------
function M.cnn(dir)
  local man = manifest(dir)
  local wbin, pbin = slurp(dir .. '/weights.bin'), slurp(dir .. '/params.bin')
  local IW, OW, PW, C = 28, 26, 13, 8
  local m = { man = man, _keep = { wbin, pbin },
              W = ffi.cast('const int8_t*', wbin), P = ffi.cast('const int32_t*', pbin),
              x = ffi.new('int32_t[784]'), h = ffi.new('int32_t[?]', man.pooled), logits = ffi.new('int32_t[10]'),
              sum2 = ffi.new('int32_t[10]') }
  function m:predict(pixels)
    local W, x, pooled = self.W, self.x, self.h
    for i = 0, 783 do x[i] = rshift(pixels[i], 1) end
    for i = 0, man.pooled - 1 do pooled[i] = -128 end
    -- conv row t, lane c holds weight t of channel c; tap t is at (t / 3, t % 3) in the window
    for y = 0, OW - 1 do
      for xx = 0, OW - 1 do
        local base = (floor(y / 2) * PW + floor(xx / 2)) * C
        for c = 0, C - 1 do
          local sum = self.P[man.p_conv + c]
          for t = 0, 8 do sum = sum + W[(man.w_conv + t) * 8 + c] * x[(y + floor(t / 3)) * IW + xx + t % 3] end
          local v = requant(sum, man.s1, true)
          if v > pooled[base + c] then pooled[base + c] = v end       -- 2x2 max-pool, channel last
        end
      end
    end
    fc_layer(W, man.w_fc, man.pooled, 10, pooled, self.P, man.p_fc, man.s2, false, self.logits, self.sum2)
    return argmax(self.logits, 10)
  end
  return m
end

-- ---------------- binarized MLP: XNOR and popcount ----------------
-- weights.bin starts at weight row w_base; thresholds.bin starts at parameter index thr_base1.
function M.bnn(dir)
  local man = manifest(dir)
  local wbin, tbin = slurp(dir .. '/weights.bin'), slurp(dir .. '/thresholds.bin')
  local R1, R2, H, NOUT = man.rows1, man.rows2, man.n_hidden, man.n_out
  local m = { man = man, _keep = { wbin, tbin },
              W = ffi.cast('const uint8_t*', wbin), T = ffi.cast('const int32_t*', tbin),
              xb = ffi.new('uint8_t[?]', 8 * R1), hb = ffi.new('uint8_t[?]', 8 * R2), scores = ffi.new('int32_t[?]', NOUT) }
  function m:predict(pixels)
    local W, xb, hb = self.W, self.xb, self.hb
    local nx, nh = 8 * R1, 8 * R2
    for k = 0, nx - 1 do xb[k] = 0xFF end                      -- unused input positions hold 1
    for j = 0, man.n_in - 1 do
      if pixels[j] < 128 then xb[rshift(j, 3)] = band(xb[rshift(j, 3)], bxor(0xFF, bit.lshift(1, band(j, 7)))) end
    end
    for k = 0, nh - 1 do hb[k] = 0xFF end
    for n = 0, H - 1 do
      local p, pc = n * nx, 0
      for k = 0, nx - 1 do pc = pc + popcount8[bxor(0xFF, bxor(W[p + k], xb[k]))] end
      if pc < self.T[n] then hb[rshift(n, 3)] = band(hb[rshift(n, 3)], bxor(0xFF, bit.lshift(1, band(n, 7)))) end
    end
    local w2, b2 = H * nx, man.thr_base2 - man.thr_base1
    for c = 0, NOUT - 1 do
      local p, pc = w2 + c * nh, 0
      for k = 0, nh - 1 do pc = pc + popcount8[bxor(0xFF, bxor(W[p + k], hb[k]))] end
      self.scores[c] = 2 * pc + self.T[b2 + c]
    end
    return argmax(self.scores, NOUT)
  end
  return m
end

-- ---------------- LUT network ----------------
-- The model is the generated SystemVerilog: one 16-bit truth table and four input indices per
-- neuron. The first index is the most significant bit of the table address.
function M.lutnet(dir)
  local man = manifest(dir)
  local sv = slurp(dir .. '/lutnet_gen.sv')
  local function layer(prefix, src, n)
    local tab, idx, count = ffi.new('uint16_t[?]', n), ffi.new('int32_t[?]', 4 * n), 0
    local pat = 'T' .. prefix .. "_(%d+) = 16'h(%x+); assign h%d+%[%d+%] = T%d+_%d+%[{" ..
                src .. '%[(%d+)%], ' .. src .. '%[(%d+)%], ' .. src .. '%[(%d+)%], ' .. src .. '%[(%d+)%]}%]'
    for k, hex, a, b, c, d in sv:gmatch(pat) do
      k = tonumber(k)
      tab[k] = tonumber(hex, 16)
      idx[4 * k], idx[4 * k + 1], idx[4 * k + 2], idx[4 * k + 3] = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
      count = count + 1
    end
    assert(count == n, string.format('lutnet_gen.sv: expected %d layer-%s neurons, found %d', n, prefix, count))
    return tab, idx
  end
  local N1, N2, G = man.n1, man.n2, man.group
  local m = { man = man, x = ffi.new('uint8_t[784]'), h1 = ffi.new('uint8_t[?]', N1), h2 = ffi.new('uint8_t[?]', N2),
              scores = ffi.new('int32_t[10]') }
  m.t1, m.i1 = layer('1', 'x', N1)
  m.t2, m.i2 = layer('2', 'h1_q', N2)
  local function run(tab, idx, n, src, dst)
    for k = 0, n - 1 do
      local a = src[idx[4 * k]] * 8 + src[idx[4 * k + 1]] * 4 + src[idx[4 * k + 2]] * 2 + src[idx[4 * k + 3]]
      dst[k] = band(rshift(tab[k], a), 1)
    end
  end
  function m:predict(pixels)
    for j = 0, 783 do self.x[j] = pixels[j] >= 128 and 1 or 0 end
    run(self.t1, self.i1, N1, self.x, self.h1)
    run(self.t2, self.i2, N2, self.h1, self.h2)
    for c = 0, 9 do
      local s = 0
      for k = c * G, c * G + G - 1 do s = s + self.h2[k] end
      self.scores[c] = s
    end
    return argmax(self.scores, 10)
  end
  return m
end

function M.load(design, dir)
  local make = M[design] or error('no reference model for design ' .. tostring(design))
  return make(dir)
end

return M
