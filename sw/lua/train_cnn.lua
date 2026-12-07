-- Small CNN for the convolution engine, trained in Lua/Torch with manual backpropagation, then
-- quantized to the hardware's INT8 arithmetic and exported with its program.
--
--   conv 3x3, 1 -> 8 channels, valid (26x26x8) -> +bias -> ReLU -> 2x2 max-pool (13x13x8, channel last)
--   -> FC 1352 -> 10 -> argmax
--
--   luajit train_cnn.lua [epochs=8] [out_dir=model/cnn]     train, save float.t7, export
--   luajit train_cnn.lua export [out_dir=model/cnn]         export again from float.t7
--
-- Integer model (what the FPGA computes; docs/spec/v2-contract.md, section 5):
--   p = b_q + 2^(s-1)                                     start value: bias plus the rounding constant
--   sum1[pos][c] = p1[c] + sum_t W1q[c][t] * x[pos + tap_t]        x = pixel >> 1
--   y1 = relu(saturate(sum1 >> s1));  pooled = largest of each 2x2 block
--   sum2 = p2 + W2q . pooled ;  y2 = saturate(sum2 >> s2) ; digit = argmax (lowest index)
-- Exports: weights.bin (conv: 9 rows at row 0, lane c = W1q[c][t]; FC: 2 groups x 1352 rows at row 16),
-- params.bin (start values: conv at 0..7, FC at 64..73), program.bin (CONV, MATVEC, ARGMAX, HALT),
-- manifest, golden.
require 'torch'
local bit   = require 'bit'
local mnist = require 'mnist'
local spec  = require 'spec.orrery'      -- instruction layouts

local EXPORT_ONLY = (arg[1] == 'export' or tonumber(arg[1]) == 0)
local EPOCHS = EXPORT_ONLY and 0 or tonumber(arg[1] or 8)
local OUT    = arg[2] or require('mnist').root .. '/model/cnn'
local C, K, NP, NPOOL, NOUT, B = 8, 9, 26 * 26, 13 * 13 * 8, 10, 64
local W_CONV, W_FC, P_CONV, P_FC = 0, 16, 0, 64

torch.manualSeed(5)
torch.setdefaulttensortype('torch.FloatTensor')

-- im2col index: patch p = y*26+x, tap t = dy*3+dx -> pixel (y+dy)*28 + (x+dx)  (1-based)
local IDX = torch.LongTensor(NP * K)
for y = 0, 25 do for x = 0, 25 do for t = 0, 8 do
  IDX[(y * 26 + x) * K + t + 1] = (y + math.floor(t / 3)) * 28 + (x + t % 3) + 1
end end end

local SX = mnist.INPUT_SCALE
local Xtr = mnist.quantized_input(mnist.images('train')):float():mul(SX)
local Ytr = mnist.labels('train'):long()
local Xte_q = mnist.quantized_input(mnist.images('t10k'))
local Xte, Yte = Xte_q:float():mul(SX), mnist.labels('t10k'):long()
local NTR = Xtr:size(1)

local W1 = torch.randn(C, K):mul(math.sqrt(2 / K))
local b1 = torch.zeros(C)
local W2 = torch.randn(NOUT, NPOOL):mul(math.sqrt(2 / NPOOL))
local b2 = torch.zeros(NOUT)

local function patches(X) return X:index(2, IDX):view(X:size(1) * NP, K) end   -- (n*676) x 9

local function forward(X)
  local n  = X:size(1)
  local P  = patches(X)
  local A  = torch.mm(P, W1:t()):add(b1:view(1, C):expand(n * NP, C))             -- (n*676) x 8
  local R  = A:clone():cmax(0)
  local R6 = R:view(n, 13, 2, 13, 2, C)
  local pooled = R6:max(3):max(5)                                                -- n x 13 x 1 x 13 x 1 x 8
  local F  = pooled:contiguous():view(n, NPOOL)                                  -- HWC
  local Z  = torch.mm(F, W2:t()):add(b2:view(1, NOUT):expand(n, NOUT))
  return { P = P, A = A, R6 = R6, pooled = pooled, F = F, Z = Z }
end

local function accuracy(X, Y)
  local ok = 0
  for s = 1, X:size(1), 500 do
    local n = math.min(500, X:size(1) - s + 1)
    local _, idx = forward(X:narrow(1, s, n)).Z:max(2)
    ok = ok + (idx:view(-1):long() - 1):eq(Y:narrow(1, s, n)):sum()
  end
  return ok / X:size(1)
end

local timer = torch.Timer()
for ep = 1, EPOCHS do
  local lr = 0.05 * 0.7 ^ (ep - 1)
  local perm = torch.randperm(NTR):long()
  local loss = 0
  for s = 1, NTR - B + 1, B do
    local id = perm:narrow(1, s, B)
    local X, y = Xtr:index(1, id), Ytr:index(1, id)
    local f = forward(X)
    local P = f.Z:clone():add(-1, f.Z:max(2):expandAs(f.Z)):exp(); P:cdiv(P:sum(2):expandAs(P))
    local dZ = P:clone()
    for i = 1, B do local c = y[i] + 1; loss = loss - math.log(math.max(P[i][c], 1e-12)); dZ[i][c] = dZ[i][c] - 1 end
    dZ:div(B)
    local dW2 = torch.mm(dZ:t(), f.F)
    local db2 = dZ:sum(1):view(NOUT)
    local dF  = torch.mm(dZ, W2)                                                 -- B x 1352
    local mask = f.R6:eq(f.pooled:expandAs(f.R6)):float()                        -- max-pool routing
    local dR  = mask:cmul(dF:view(B, 13, 1, 13, 1, C):expandAs(f.R6)):contiguous():view(B * NP, C)
    local dA  = dR:cmul(f.A:gt(0):float())                                       -- ReLU
    local dW1 = torch.mm(dA:t(), f.P)                                            -- 8 x 9
    local db1 = dA:sum(1):view(C)
    W2:add(-lr, dW2); b2:add(-lr, db2); W1:add(-lr, dW1); b1:add(-lr, db1)
  end
  print(string.format('epoch %d  lr %.4f  loss %.4f  test acc %.2f%%  (%.0f s)', ep, lr, loss / NTR, 100 * accuracy(Xte, Yte), timer:time().real))
  io.stdout:flush()
end

-- the float model is kept, so the export can be repeated without training
if EXPORT_ONLY then
  local m = torch.load(OUT .. '/float.t7')
  W1, b1, W2, b2 = m.W1, m.b1, m.W2, m.b2
else
  os.execute('mkdir "' .. OUT:gsub('/', '\\') .. '" 2>nul')
  torch.save(OUT .. '/float.t7', { W1 = W1, b1 = b1, W2 = W2, b2 = b2 })
end

-- ---------------- quantization (power-of-two shifts, calibrated on 2000 training images) ----------------
local function qw(W) local s = torch.abs(W):max() / 127; return torch.round(W / s):clamp(-128, 127):int(), s end
local function log2(v) return math.log(v) / math.log(2) end
local W1q, sw1 = qw(W1)
local W2q, sw2 = qw(W2)
local cal = forward(Xtr:narrow(1, 1, 2000))
local s1 = math.max(1, math.ceil(log2(cal.R6:max() / (127 * sw1 * SX))))
local sh = sw1 * SX * 2 ^ s1
local s2 = math.max(1, math.ceil(log2(torch.abs(cal.Z):max() / (127 * sw2 * sh))))
local b1q = torch.round(b1 / (sw1 * SX)):int()
local b2q = torch.round(b2 / (sw2 * sh)):int()
-- start values: the rounding constant goes in with the bias, so the hardware only shifts
local function start_values(bq, s) return s > 0 and bq + 2 ^ (s - 1) or bq:clone() end
local p1q, p2q = start_values(b1q, s1), start_values(b2q, s2)

-- Accumulator width: every partial sum of an output is bounded by |p| + X * sum|W_q|. The conv
-- layer reads pixels >> 1 and the FC layer reads ReLU outputs, so X = 127 for both.
local function bound(Wq, pq, X)
  return (torch.abs(Wq:double()):sum(2):view(-1) * X + torch.abs(pq:double())):max()
end
local function signed_bits(B) local n = 1; while 2 ^ (n - 1) - 1 < B do n = n + 1 end; return n end
local B1, B2 = bound(W1q, p1q, 127), bound(W2q, p2q, 127)
local acc_bits = math.max(signed_bits(B1), signed_bits(B2))
assert(acc_bits <= 32, 'this model needs ' .. acc_bits .. '-bit accumulators; the hardware has at most 32')

local IDXq = IDX
local function int_forward(Xq)                                                   -- Xq: n x 784 IntTensor 0..127
  local n  = Xq:size(1)
  local P  = Xq:index(2, IDXq):view(n * NP, K)
  local a1 = torch.mm(P, W1q:t()) + p1q:view(1, C):expand(n * NP, C)                -- exact int32
  local y1 = torch.arshift(a1, s1):clamp(-128, 127):cmax(0)
  local pooled = y1:view(n, 13, 2, 13, 2, C):max(3):max(5):contiguous():view(n, NPOOL)
  local a2 = torch.mm(pooled, W2q:t()) + p2q:view(1, NOUT):expand(n, NOUT)
  local y2 = torch.arshift(a2, s2):clamp(-128, 127)
  local _, idx = y2:max(2)
  return pooled, y2, idx:view(-1):long() - 1
end

local pred = torch.LongTensor(Xte_q:size(1))
local pooled50, logits50
for s = 1, Xte_q:size(1), 500 do
  local n = math.min(500, Xte_q:size(1) - s + 1)
  local pl, lg, pr = int_forward(Xte_q:narrow(1, s, n))
  pred:narrow(1, s, n):copy(pr)
  if s == 1 then pooled50, logits50 = pl:narrow(1, 1, 50):clone(), lg:narrow(1, 1, 50):clone() end
end
local float_acc, int_acc = accuracy(Xte, Yte), pred:eq(Yte):sum() / Yte:size(1)
print(string.format('CNN: float %.2f%%  int8 %.2f%%  s1=%d s2=%d  accumulator width %d bits proven (bounds %d and %d)',
  100 * float_acc, 100 * int_acc, s1, s2, acc_bits, B1, B2))

-- ---------------- export ----------------
os.execute('mkdir "' .. (OUT .. '/golden'):gsub('/', '\\') .. '" 2>nul')
local function b8(v) return string.char(bit.band(v, 255)) end
local function le32(v) return string.char(bit.band(v, 255), bit.band(bit.rshift(v, 8), 255), bit.band(bit.rshift(v, 16), 255), bit.band(bit.rshift(v, 24), 255)) end

local rows = {}
for t = 1, K do for c = 1, 8 do rows[#rows + 1] = b8(W1q[c][t]) end end                 -- rows 0..8
for _ = K + 1, W_FC do for _ = 1, 8 do rows[#rows + 1] = '\0' end end                   -- pad to row 16
for g = 0, 1 do for i = 1, NPOOL do for L = 0, 7 do
  local o = 8 * g + L
  rows[#rows + 1] = b8(o < NOUT and W2q[o + 1][i] or 0)
end end end
local f = assert(io.open(OUT .. '/weights.bin', 'wb')); f:write(table.concat(rows)); f:close()

local params = {}
for k = 0, 255 do
  local v = 0
  if k < C then v = p1q[k + 1] elseif k >= P_FC and k < P_FC + NOUT then v = p2q[k - P_FC + 1] end
  params[#params + 1] = le32(v)
end
f = assert(io.open(OUT .. '/params.bin', 'wb')); f:write(table.concat(params)); f:close()

-- the program, assembled from the interface definition (spec/orrery.lua)
local A, Bb = 1, 2
local prog = spec.assemble('CONV',   { src = A, dst = Bb, relu = 1, pool = 1, shift = s1, in_w = 28, in_h = 28, w_row = W_CONV, param_base = P_CONV })
          .. spec.assemble('MATVEC', { src = Bb, dst = A, shift = s2, n_in = NPOOL, w_row = W_FC, n_groups = 2, param_base = P_FC })
          .. spec.assemble('ARGMAX', { src = A, length = NOUT })
          .. spec.assemble('HALT')
f = assert(io.open(OUT .. '/program.bin', 'wb')); f:write(prog); f:close()

f = assert(io.open(OUT .. '/manifest.txt', 'w'))
for _, kv in ipairs{ {'conv_channels', C}, {'pooled', NPOOL}, {'s1', s1}, {'s2', s2}, {'w_conv', W_CONV}, {'w_fc', W_FC},
    {'p_conv', P_CONV}, {'p_fc', P_FC}, {'acc_bits', acc_bits}, {'float_test_acc', float_acc}, {'int8_test_acc', int_acc} } do
  f:write(kv[1], ' = ', tostring(kv[2]), '\n')
end
f:close()
f = assert(io.open(OUT .. '/golden/pred_all.txt', 'w'))
for i = 1, pred:size(1) do f:write(tostring(pred[i]), '\n') end
f:close()
local fp, fl = assert(io.open(OUT .. '/golden/pooled.txt', 'w')), assert(io.open(OUT .. '/golden/logits.txt', 'w'))
for i = 1, 50 do
  local a, b = {}, {}
  for k = 1, NPOOL do a[k] = tostring(pooled50[i][k]) end
  for k = 1, NOUT do b[k] = tostring(logits50[i][k]) end
  fp:write(table.concat(a, ' '), '\n'); fl:write(table.concat(b, ' '), '\n')
end
fp:close(); fl:close()
print('exported ' .. OUT)
