-- Binarized MLP 784 -> 256 -> 10 on MNIST, trained in Lua/Torch with straight-through estimators,
-- batch normalisation and Adam. Backpropagation is written out by hand (the Torch core has no nn
-- package).
--
--   x  = +1 if pixel >= 128 else -1                          binarized input
--   a  = sign(W1) . x                                          integer, -784 .. 784
--   u  = g * (a - mean) / std + be ;  h = sign(u)              batch normalisation, binary hidden layer
--   z  = (sign(W2) . h) / 16 + b2                              class scores
--
-- Integer inference (what the FPGA does). The batch normalisation costs no hardware: it only
-- changes the threshold each neuron compares its popcount with.
--   pc1[n] = popcount(XNOR(w1_n, x)) over 13 x 64 = 832 bits. The 48 unused positions hold 1 in both
--            the input and the weights, so pc1 = (a + 880) / 2.
--   h[n]   = pc1[n] >= T1[n]
--            u >= 0 means a >= th with th = mean - be * std / g when g > 0, so T1 = ceil((880 + th) / 2).
--            When g < 0 the test is a <= th. The exporter then inverts that neuron's 784 weights,
--            which turns a into -a, and stores T1 = ceil((880 - th) / 2).
--   s[c]   = 2 * popcount(XNOR(w2_c, h)) + B2[c]   with B2 = round(16 * b2) - 256
--   digit  = argmax s (lowest index on ties)
--
--   luajit train_bnn.lua [epochs=15] [out_dir=...model/bnn]     train, save float.t7, export
--   luajit train_bnn.lua export [out_dir=...model/bnn]          export again from float.t7
require 'torch'
local bit   = require 'bit'
local mnist = require 'mnist'
local spec  = require 'spec.orrery'      -- instruction layouts

local EPOCHS = (arg[1] == 'export') and 0 or tonumber(arg[1] or 15)
local OUT    = arg[2] or require('mnist').root .. '/model/bnn'
local NIN, H, NOUT, B = 784, 256, 10, 100
local ROWS1, ROWS2 = 13, 4                        -- 64-bit rows per neuron (832 and 256 bits)
local W_BASE, THR_BASE1, THR_BASE2, PC = 8192, 128, 384, 8   -- coexists with the INT8 model (bias 0..73)
local BN_EPS, BN_MOMENTUM = 1e-5, 0.1
assert(THR_BASE1 + H <= THR_BASE2 and THR_BASE2 + NOUT <= 512, "threshold / bias regions overlap")

torch.manualSeed(7)
torch.setdefaulttensortype('torch.FloatTensor')

local function binarize(bytes) return bytes:ge(128):float():mul(2):add(-1) end   -- {-1,+1}
local Xtr, Ytr = binarize(mnist.images('train')), mnist.labels('train'):long()
local Xte, Yte = binarize(mnist.images('t10k')),  mnist.labels('t10k'):long()
local NTR = Xtr:size(1)

local function sgn(t) return t:ge(0):float():mul(2):add(-1) end                  -- sign, 0 -> +1

local W1 = torch.rand(H, NIN):add(-0.5):mul(0.2)
local g  = torch.ones(H)                          -- batch-norm scale
local be = torch.zeros(H)                         -- batch-norm shift
local W2 = torch.rand(NOUT, H):add(-0.5):mul(0.2)
local b2 = torch.zeros(NOUT)
local rm, rv = torch.zeros(H), torch.ones(H):mul(NIN)   -- running mean and variance of a (used for inference)
local params = { W1, g, be, W2, b2 }

-- Adam
local adam = {}
for i, p in ipairs(params) do adam[i] = { m = p:clone():zero(), v = p:clone():zero() } end
local step = 0
local function adam_update(grads, lr)
  step = step + 1
  local b1c, b2c = 1 - 0.9 ^ step, 1 - 0.999 ^ step
  for i, p in ipairs(params) do
    local gr, s = grads[i], adam[i]
    s.m:mul(0.9):add(0.1, gr)
    s.v:mul(0.999):addcmul(0.001, gr, gr)
    local mh = s.m / b1c
    local vh = torch.sqrt(s.v / b2c):add(1e-8)
    p:add(-lr, mh:cdiv(vh))
  end
  W1:clamp(-1, 1); W2:clamp(-1, 1)                -- keep latent weights where the STE is alive
end

-- Forward pass. train = true: normalise with the batch statistics and update the running ones.
local function forward(X, train)
  local n  = X:size(1)
  local Wb1, Wb2 = sgn(W1), sgn(W2)
  local a  = torch.mm(X, Wb1:t())
  local mean, var
  if train then
    mean = a:mean(1):view(H)
    var  = (a - mean:view(1, H):expand(n, H)):pow(2):mean(1):view(H)
    rm:mul(1 - BN_MOMENTUM):add(BN_MOMENTUM, mean)
    rv:mul(1 - BN_MOMENTUM):add(BN_MOMENTUM, var)
  else
    mean, var = rm, rv
  end
  local std  = torch.sqrt(var + BN_EPS)
  local ahat = (a - mean:view(1, H):expand(n, H)):cdiv(std:view(1, H):expand(n, H))
  local u  = torch.cmul(ahat, g:view(1, H):expand(n, H)):add(be:view(1, H):expand(n, H))
  local h  = sgn(u)
  local z  = torch.mm(h, Wb2:t()):div(16):add(b2:view(1, NOUT):expand(n, NOUT))
  return u, h, z, Wb1, Wb2, ahat, std
end

local function accuracy(X, Y)
  local correct = 0
  for s = 1, X:size(1), 1000 do
    local n = math.min(1000, X:size(1) - s + 1)
    local _, _, z = forward(X:narrow(1, s, n), false)
    local _, idx = z:max(2)
    correct = correct + (idx:view(-1):long() - 1):eq(Y:narrow(1, s, n)):sum()
  end
  return correct / X:size(1)
end

local timer = torch.Timer()
if EPOCHS == 0 then
  local m = torch.load(OUT .. "/float.t7")
  W1, g, be, W2, b2, rm, rv = m.W1, m.g, m.be, m.W2, m.b2, m.rm, m.rv
end
for ep = 1, EPOCHS do
  local lr = 0.01 * 0.8 ^ (ep - 1)
  local perm = torch.randperm(NTR):long()
  local loss = 0
  for s = 1, NTR - B + 1, B do
    local idx = perm:narrow(1, s, B)
    local X, y = Xtr:index(1, idx), Ytr:index(1, idx)
    local u, h, z, _, Wb2, ahat, std = forward(X, true)
    local P = z:clone():add(-1, z:max(2):expandAs(z)):exp()
    P:cdiv(P:sum(2):expandAs(P))
    local dz = P:clone()
    for i = 1, B do
      local c = y[i] + 1
      loss = loss - math.log(math.max(P[i][c], 1e-12))
      dz[i][c] = dz[i][c] - 1
    end
    dz:div(B)
    local db2 = dz:sum(1):view(NOUT)
    local da2 = dz / 16
    local dW2 = torch.mm(da2:t(), h):cmul(torch.abs(W2):le(1):float())          -- STE
    local du  = torch.mm(da2, Wb2):cmul(torch.abs(u):le(1):float())             -- hardtanh STE
    -- batch normalisation, backwards: u = g * ahat + be, ahat = (a - mean) / std
    local dg    = torch.cmul(du, ahat):sum(1):view(H)
    local dbe   = du:sum(1):view(H)
    local dahat = torch.cmul(du, g:view(1, H):expand(B, H))
    local s1    = dahat:sum(1):expand(B, H)                                      -- sum over the batch
    local s2    = torch.cmul(dahat, ahat):sum(1):expand(B, H)
    local da    = (dahat * B - s1 - torch.cmul(ahat, s2)):cdiv(std:view(1, H):expand(B, H)):div(B)
    local dW1   = torch.mm(da:t(), X):cmul(torch.abs(W1):le(1):float())
    adam_update({ dW1, dg, dbe, dW2, db2 }, lr)
  end
  print(string.format('epoch %2d  lr %.5f  loss %.4f  test acc (float/STE model) %.2f%%  (%.0f s)',
    ep, lr, loss / NTR, 100 * accuracy(Xte, Yte), timer:time().real))
end

os.execute('mkdir "' .. OUT:gsub('/', '\\') .. '" 2>nul')
if EPOCHS > 0 then                                -- kept so the model can be exported again without retraining
  torch.save(OUT .. "/float.t7", { W1 = W1, g = g, be = be, W2 = W2, b2 = b2, rm = rm, rv = rv })
end

-- ---------------- integer model + export ----------------
os.execute('mkdir "' .. (OUT .. '/golden'):gsub('/', '\\') .. '" 2>nul')
-- Fold the batch normalisation into one integer threshold per hidden neuron. A neuron with a
-- negative scale has its incoming weights inverted, so the hardware test is always pc >= T.
local Wb1 = sgn(W1)
local T1, B2, flipped = {}, {}, 0
do
  local std = torch.sqrt(rv + BN_EPS)
  for n = 1, H do
    if g[n] > 0 then
      T1[n] = math.ceil((880 + (rm[n] - be[n] * std[n] / g[n])) / 2)
    elseif g[n] < 0 then
      Wb1[n]:mul(-1); flipped = flipped + 1
      T1[n] = math.ceil((880 - (rm[n] - be[n] * std[n] / g[n])) / 2)
    else
      T1[n] = (be[n] >= 0) and 0 or 1000         -- constant neuron: always 1, or never
    end
  end
end
for c = 1, NOUT do B2[c] = math.floor(16 * b2[c] + 0.5) - 256 end
local W1b = Wb1:ge(0)                              -- ByteTensor of bits, 1 = +1
local W2b = W2:ge(0)

-- integer reference over the whole test set (popcounts via +-1 dot products, exact in float)
local Wb2 = sgn(W2)
local function int_forward(X)
  local n = X:size(1)
  local dot1 = torch.mm(X, Wb1:t())                   -- exact integers in [-784, 784]
  local pc1  = (dot1 + 880):div(2)                    -- popcount over the padded 832 bits
  local h    = torch.FloatTensor(n, H)
  for i = 1, n do for k = 1, H do h[i][k] = (pc1[i][k] >= T1[k]) and 1 or -1 end end
  local dot2 = torch.mm(h, Wb2:t())                   -- [-256, 256]
  local pc2  = (dot2 + 256):div(2)
  local sc   = torch.FloatTensor(n, NOUT)
  for i = 1, n do for c = 1, NOUT do sc[i][c] = 2 * pc2[i][c] + B2[c] end end
  local _, idx = sc:max(2)
  return h, sc, idx:view(-1):long() - 1
end
local hT, scT, predT = int_forward(Xte)
local int_acc = predT:eq(Yte):sum() / Xte:size(1)
local float_acc = accuracy(Xte, Yte)
print(string.format('BNN: float/STE %.2f%%   integer (FPGA arithmetic) %.2f%%   (%d of %d neurons had a negative scale)',
  100 * float_acc, 100 * int_acc, flipped, H))

-- weight rows (little-endian 64-bit rows; bit j of row r = input r*64 + j; pad bits = 1)
local function rows_for(bits, n_neurons, n_in, n_rows, buf)
  for k = 1, n_neurons do
    for r = 0, n_rows - 1 do
      for byte = 0, 7 do
        local v = 0
        for b = 0, 7 do
          local j = r * 64 + byte * 8 + b
          local one = (j >= n_in) or (bits[k][j + 1] == 1)
          if one then v = v + 2 ^ b end
        end
        buf[#buf + 1] = string.char(v)
      end
    end
  end
end
local rows = {}
rows_for(W1b, H, NIN, ROWS1, rows)
local W_BASE2 = W_BASE + H * ROWS1
rows_for(W2b, NOUT, H, ROWS2, rows)
local f = assert(io.open(OUT .. '/weights.bin', 'wb')); f:write(table.concat(rows)); f:close()

local function le32(v)
  return string.char(bit.band(v, 255), bit.band(bit.rshift(v, 8), 255), bit.band(bit.rshift(v, 16), 255), bit.band(bit.rshift(v, 24), 255))
end
local thr = {}
for n = 1, H    do thr[#thr + 1] = le32(T1[n]) end
for _ = H + 1, THR_BASE2 - THR_BASE1 do thr[#thr + 1] = le32(0) end
for c = 1, NOUT do thr[#thr + 1] = le32(B2[c]) end
f = assert(io.open(OUT .. '/thresholds.bin', 'wb')); f:write(table.concat(thr)); f:close()   -- at bias index 256

-- the program, loaded at pc 8 and assembled from the interface definition (spec/orrery.lua):
-- hidden layer from bit buffer 0 to bit buffer 1, output layer (scores to TRACE, argmax), HALT
local prog = spec.assemble('BNN', { src = 0, dst = 1, rows = ROWS1, n_out = H, w_row = W_BASE, param_base = THR_BASE1 })
          .. spec.assemble('BNN', { out_layer = 1, src = 1, dst = 0, rows = ROWS2, n_out = NOUT, w_row = W_BASE2, param_base = THR_BASE2 })
          .. spec.assemble('HALT')
f = assert(io.open(OUT .. '/program.bin', 'wb')); f:write(prog); f:close()

f = assert(io.open(OUT .. '/manifest.txt', 'w'))
for _, kv in ipairs{ {'n_in', NIN}, {'n_hidden', H}, {'n_out', NOUT}, {'rows1', ROWS1}, {'rows2', ROWS2},
    {'w_base', W_BASE}, {'w_base2', W_BASE2}, {'thr_base1', THR_BASE1}, {'thr_base2', THR_BASE2}, {'pc', PC},
    {'float_test_acc', float_acc}, {'int_test_acc', int_acc} } do
  f:write(kv[1], ' = ', tostring(kv[2]), '\n')
end
f:close()

-- golden: predictions for all 10k, plus hidden bits / scores for the first 200
f = assert(io.open(OUT .. '/golden/pred_all.txt', 'w'))
for i = 1, Xte:size(1) do f:write(tostring(predT[i]), '\n') end
f:close()
local fh, fs = assert(io.open(OUT .. '/golden/hidden.txt', 'w')), assert(io.open(OUT .. '/golden/scores.txt', 'w'))
for i = 1, 200 do
  local hb, sv = {}, {}
  for k = 1, H do hb[k] = hT[i][k] > 0 and '1' or '0' end
  for c = 1, NOUT do sv[c] = string.format('%d', scT[i][c]) end
  fh:write(table.concat(hb), '\n'); fs:write(table.concat(sv, ' '), '\n')
end
fh:close(); fs:close()
print('exported ' .. OUT)
