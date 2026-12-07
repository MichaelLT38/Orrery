-- Train a float 784-64-10 ReLU MLP on MNIST with plain SGD and hand-written backprop
-- (the Torch core has no nn package). Input = the hardware's quantized pixel (pixel>>1)
-- scaled to float, so the float and INT8 models see identical inputs.
--
--   luajit train_mlp.lua [epochs=15] [out_dir=model/mlp]
require 'torch'
local mnist = require 'mnist'

local EPOCHS = tonumber(arg[1] or 15)
local OUT    = arg[2] or require('mnist').root .. '/model/mlp'
local H, B   = 64, 64

torch.manualSeed(1)
torch.setdefaulttensortype('torch.FloatTensor')

local function load(split)
  local x = mnist.quantized_input(mnist.images(split)):float():mul(mnist.INPUT_SCALE)
  local y = mnist.labels(split):long()           -- 0..9
  return x, y
end
local Xtr, Ytr = load('train')
local Xte, Yte = load('t10k')
local NTR = Xtr:size(1)

local W1 = torch.randn(H, 784):mul(math.sqrt(2 / 784))
local b1 = torch.zeros(H)
local W2 = torch.randn(10, H):mul(math.sqrt(2 / H))
local b2 = torch.zeros(10)

local function forward(X)
  local n  = X:size(1)
  local A1 = torch.mm(X, W1:t()):add(b1:view(1, H):expand(n, H))
  local Hh = A1:clone():cmax(0)
  local Z  = torch.mm(Hh, W2:t()):add(b2:view(1, 10):expand(n, 10))
  return A1, Hh, Z
end

local function accuracy(X, Y)
  local _, _, Z = forward(X)
  local _, idx = Z:max(2)                       -- 1-based
  return (idx:view(-1):long() - 1):eq(Y):sum() / X:size(1)
end

local timer = torch.Timer()
for ep = 1, EPOCHS do
  local lr = 0.2 * 0.85 ^ (ep - 1)
  local perm = torch.randperm(NTR):long()
  local loss = 0
  for s = 1, NTR - B + 1, B do
    local idx = perm:narrow(1, s, B)
    local X, y = Xtr:index(1, idx), Ytr:index(1, idx)
    local A1, Hh, Z = forward(X)

    -- softmax cross-entropy
    local zmax = Z:max(2)
    local P = Z:clone():add(-1, zmax:expandAs(Z)):exp()
    P:cdiv(P:sum(2):expandAs(P))
    local dZ = P:clone()
    for i = 1, B do
      local c = y[i] + 1
      loss = loss - math.log(math.max(P[i][c], 1e-12))
      dZ[i][c] = dZ[i][c] - 1
    end
    dZ:div(B)

    -- backprop
    local dW2 = torch.mm(dZ:t(), Hh)
    local db2 = dZ:sum(1):view(10)
    local dH  = torch.mm(dZ, W2):cmul(A1:gt(0):float())
    local dW1 = torch.mm(dH:t(), X)
    local db1 = dH:sum(1):view(H)

    W2:add(-lr, dW2); b2:add(-lr, db2)
    W1:add(-lr, dW1); b1:add(-lr, db1)
  end
  print(string.format('epoch %d  lr %.4f  loss %.4f  test acc %.2f%%  (%.0f s)',
    ep, lr, loss / NTR, 100 * accuracy(Xte, Yte), timer:time().real))
end

os.execute('mkdir "' .. OUT:gsub('/', '\\') .. '" 2>nul')
torch.save(OUT .. '/float.t7', { W1 = W1, b1 = b1, W2 = W2, b2 = b2, test_acc = accuracy(Xte, Yte) })
print('saved ' .. OUT .. '/float.t7')
