-- Re-pin check for the Torch build: recompute every golden prediction from the EXPORTED integer
-- models (what the FPGA runs) and compare with model/<name>/golden/pred_all.txt. Nothing is written.
--   luajit tools/torch.lua sw/tests/check_goldens.lua
-- Uses only integer Torch arithmetic (IntTensor mm, arshift, clamp, cmax, index, max), the
-- operations the golden models depend on. A new Torch is safe to pin if this reports 0 mismatches
-- for all three models (the LUT net's golden values need no Torch arithmetic).
require 'torch'
local bit   = require 'bit'
local mnist = require 'mnist'
local ROOT = mnist.root

local function read_bytes(path)
  local f = assert(io.open(path, 'rb')); local s = f:read('*a'); f:close(); return s
end
local function i8(b) return b > 127 and b - 256 or b end
local function le32(s, k)                       -- signed int32 at 0-based index k
  local b0, b1, b2, b3 = s:byte(4 * k + 1, 4 * k + 4)
  local v = b0 + 256 * b1 + 65536 * b2 + 16777216 * b3
  return v >= 2147483648 and v - 4294967296 or v
end
local function manifest(dir)
  local m = {}
  for line in io.lines(dir .. '/manifest.txt') do local k, v = line:match('^(%S+)%s*=%s*(.+)$'); if k then m[k] = tonumber(v) or v end end
  return m
end
local function golden(dir)
  local t = {}; for line in io.lines(dir .. '/golden/pred_all.txt') do t[#t + 1] = tonumber(line) end; return t
end
-- weights for a MATVEC layer: row (g, i) = w_base + g*n_in + i, lane L -> neuron 8g+L
local function matvec_weights(wbin, w_base, n_in, n_out)
  local W = torch.IntTensor(n_out, n_in)
  for o = 0, n_out - 1 do
    local g, L = math.floor(o / 8), o % 8
    for i = 0, n_in - 1 do W[o + 1][i + 1] = i8(wbin:byte(8 * (w_base + g * n_in + i) + L + 1)) end
  end
  return W
end
local function param_vec(pbin, base, n)       -- start values: bias plus the rounding constant
  local p = torch.IntTensor(n); for k = 0, n - 1 do p[k + 1] = le32(pbin, base + k) end; return p
end
local function requant(acc, p, s, relu)          -- saturate(arshift(start value + products, s)) [, ReLU]
  local n = acc:size(1)
  local y = torch.arshift(acc + p:view(1, p:size(1)):expand(n, p:size(1)), s):clamp(-128, 127)
  if relu then y:cmax(0) end
  return y
end
local function argmax(y) local _, idx = y:max(2); return idx:view(-1):long() - 1 end   -- lowest index wins ties

local Xb = mnist.images('t10k')                  -- 10000 x 784 bytes
local Xq = mnist.quantized_input(Xb)             -- pixel >> 1 as IntTensor
local N  = Xq:size(1)
local bad_total = 0
local function compare(name, pred, gold)
  local bad = 0
  for i = 1, N do if pred[i] ~= gold[i] then bad = bad + 1 end end
  print(string.format('%-8s %5d / %d predictions identical to golden/pred_all.txt%s', name, N - bad, N, bad > 0 and '   <-- MISMATCH' or ''))
  bad_total = bad_total + bad
end

-- ---------------- INT8 MLP (model/mlp) ----------------
do
  local dir = ROOT .. '/model/mlp'; local m = manifest(dir)
  local wbin, pbin = read_bytes(dir .. '/weights.bin'), read_bytes(dir .. '/params.bin')
  local W1 = matvec_weights(wbin, m.l1_w_base, m.l1_n_in, m.l1_n_out)
  local W2 = matvec_weights(wbin, m.l2_w_base, m.l2_n_in, m.l2_n_out)
  local b1, b2 = param_vec(pbin, m.l1_param_base, m.l1_n_out), param_vec(pbin, m.l2_param_base, m.l2_n_out)
  local h = requant(torch.mm(Xq, W1:t()), b1, m.l1_shift, m.l1_relu == 1)
  local z = requant(torch.mm(h, W2:t()), b2, m.l2_shift, m.l2_relu == 1)
  compare('mlp', argmax(z), golden(dir))
end

-- ---------------- CNN (model/cnn): conv 3x3x8 + ReLU + 2x2 max-pool + FC ----------------
do
  local dir = ROOT .. '/model/cnn'; local m = manifest(dir)
  local wbin, pbin = read_bytes(dir .. '/weights.bin'), read_bytes(dir .. '/params.bin')
  local C, K = 8, 9
  local W1 = torch.IntTensor(C, K)               -- conv row t, lane c = W1[c][t]
  for t = 0, K - 1 do for c = 0, C - 1 do W1[c + 1][t + 1] = i8(wbin:byte(8 * (m.w_conv + t) + c + 1)) end end
  local W2 = matvec_weights(wbin, m.w_fc, m.pooled, 10)
  local b1, b2 = param_vec(pbin, m.p_conv, C), param_vec(pbin, m.p_fc, 10)
  local IDX = torch.LongTensor(676 * K)          -- im2col indices (patch p = y*26+x, tap t = dy*3+dx)
  for y = 0, 25 do for x = 0, 25 do for t = 0, 8 do
    IDX[(y * 26 + x) * K + t + 1] = (y + math.floor(t / 3)) * 28 + (x + t % 3) + 1
  end end end
  local pred = torch.LongTensor(N)
  for s = 1, N, 500 do
    local n = math.min(500, N - s + 1)
    local P  = Xq:narrow(1, s, n):index(2, IDX):view(n * 676, K)
    local y1 = requant(torch.mm(P, W1:t()), b1, m.s1, true)
    local pooled = y1:view(n, 13, 2, 13, 2, C):max(3):max(5):contiguous():view(n, m.pooled)
    pred:narrow(1, s, n):copy(argmax(requant(torch.mm(pooled, W2:t()), b2, m.s2, false)))
  end
  compare('cnn', pred, golden(dir))
end

-- ---------------- BNN (model/bnn): XNOR-popcount via +-1 dot products ----------------
do
  local dir = ROOT .. '/model/bnn'; local m = manifest(dir)
  local wbin, tbin = read_bytes(dir .. '/weights.bin'), read_bytes(dir .. '/thresholds.bin')
  local H, R1, R2 = m.n_hidden, m.rows1, m.rows2
  local function pm1(neurons, n_in, rows, row0)  -- +-1 weight matrix from packed bit rows (1 = +1)
    local W = torch.IntTensor(neurons, n_in)
    for k = 0, neurons - 1 do for j = 0, n_in - 1 do
      local byte = wbin:byte(8 * (row0 + k * rows) + math.floor(j / 8) + 1)
      W[k + 1][j + 1] = (bit.band(bit.rshift(byte, j % 8), 1) == 1) and 1 or -1
    end end
    return W
  end
  local W1 = pm1(H, m.n_in, R1, 0)
  local W2 = pm1(m.n_out, H, R2, H * R1)
  local T1 = torch.IntTensor(H); for k = 0, H - 1 do T1[k + 1] = le32(tbin, k) end
  local B2 = torch.IntTensor(m.n_out); for c = 0, m.n_out - 1 do B2[c + 1] = le32(tbin, (m.thr_base2 - m.thr_base1) + c) end
  local X = Xb:ge(128):int():mul(2):add(-1)                                  -- +-1 inputs
  -- popcount of XNOR over the 64*R1 = 832 row bits: the 48 pad bits (1 in both) always match, so
  -- popcount = (dot over the 784 real inputs + pad + 832) / 2 = (dot + 880) / 2
  local pad = 64 * R1 - m.n_in
  local pc1 = (torch.mm(X, W1:t()) + (pad + 64 * R1)) / 2
  local hb = pc1:ge(T1:view(1, H):expand(N, H)):int():mul(2):add(-1)        -- hidden bits as +-1
  local pc2 = (torch.mm(hb, W2:t()) + H) / 2
  local sc = pc2 * 2 + B2:view(1, m.n_out):expand(N, m.n_out)
  compare('bnn', argmax(sc), golden(dir))
end

print(bad_total == 0 and 'GOLDENS OK: this Torch build reproduces every exported model bit for bit'
                      or ('GOLDENS FAIL: ' .. bad_total .. ' mismatches'))
if bad_total ~= 0 then os.exit(1) end
