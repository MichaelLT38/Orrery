-- LUT network (after LogicNets and NeuraLUT, sized for the 4-input LUTs of the iCE40).
-- Every neuron is a Boolean function of four inputs, which is one LUT4. Training learns the
-- 16 entries of each neuron's truth table: the table lookup is made differentiable through its
-- multilinear extension, and the binarization is trained with straight-through estimators.
-- The trained tables are written out as SystemVerilog constants and become the circuit.
--
--   784 binarised pixels -> 1024 LUT4 neurons (4 pixels from a local 5x5 patch each)
--                        ->  500 LUT4 neurons (4 random layer-1 outputs each)
--                        ->  10 class scores = popcount of a dedicated group of 50 neurons
--   digit = argmax score (lowest index wins ties)
--
--   luajit train_lutnet.lua [epochs=20] [out_dir=build/lutnet] [local|random] [key=value ...] [export]
--     w2=48          half-width of the layer-2 window, in layer-1 neurons (with 'local')
--     n1=1024        layer-1 neurons
--     n2=500         layer-2 neurons, a multiple of 10
--     order=anchor   order of the layer-2 neurons inside each class group in the generated logic:
--                    'anchor' sorts them by the position of their inputs, 'index' keeps the order
--                    in which they were created, and 'file:<path>' takes the order from a Lua file
--                    that returns orders[c] for c = 0..9, each a list of the class's neurons by
--                    their number of creation (labs/08-popcount-order writes such a file). The
--                    function of the network is the same in every order.
--     export         no training: read <out_dir>/model.t7 and write the logic again
--
-- The trained tables and connections are saved as <out_dir>/model.t7, so that the logic can be
-- written again in another order without training again.
--
-- After training, run  luajit tools/lutnet_input.lua <out_dir>  : it finds the rectangle of
-- pixels the new network reads and writes lutnet_in_pkg.sv and the manifest keys that the
-- hardware and the host need.
require 'torch'
local mnist = require 'mnist'

local EPOCHS = tonumber(arg[1] or 20)
local OUT    = arg[2] or require('mnist').root .. '/build/lutnet'
local opt    = { w2 = 48, n1 = 1024, n2 = 500, order = 'anchor', export = false }
for i = 4, #arg do
  local k, v = arg[i]:match('^(%w+)=(.+)$')
  if arg[i] == 'export' then opt.export = true
  elseif k and opt[k] ~= nil then opt[k] = tonumber(v) or v
  else error('unknown option ' .. arg[i], 0) end
end
local order_file = tostring(opt.order):match('^file:(.+)$')
assert(opt.order == 'anchor' or opt.order == 'index' or order_file, 'order must be anchor, index or file:<path>')
local saved = opt.export and torch.load(OUT .. '/model.t7') or nil
if saved then opt.n1, opt.n2, opt.w2 = saved.n1, saved.n2, saved.w2 end
local NIN, N1, N2, F, NC, B = 784, opt.n1, opt.n2, 4, 10, 100
local G = N2 / NC
assert(G == math.floor(G) and G <= 64, 'n2 must be a multiple of 10, at most 640')
local SCALE = 0.25                                   -- logits = SCALE * (group popcount in +-1)

torch.manualSeed(11)
torch.setdefaulttensortype('torch.FloatTensor')

local function binarize(bytes) return bytes:ge(128):float():mul(2):add(-1) end
local Xtr, Ytr = binarize(mnist.images('train')), mnist.labels('train'):long()
local Xte, Yte = binarize(mnist.images('t10k')),  mnist.labels('t10k'):long()
local NTR = Xtr:size(1)

-- ---------------- connectivity (fixed, sparse) ----------------
-- CONN = 'local' (default): layer-1 neurons are ordered by patch position and each layer-2
-- neuron takes 4 inputs from a window of nearby layer-1 neurons. On the FPGA this keeps the
-- wiring short: with CONN = 'random' (1024 + 500 neurons) the iCE40 router ran out of wires.
local CONN = (saved and saved.conn) or arg[3] or 'local'
local W2   = opt.w2                                  -- layer-2 window (+- neurons) for 'local'
local centers = {}
for n = 1, N1 do centers[n] = { torch.random(4, 23), torch.random(4, 23) } end
if CONN == 'local' then
  table.sort(centers, function(a, b) return (a[1] * 28 + a[2]) < (b[1] * 28 + b[2]) end)
end
local conn1 = torch.LongTensor(N1, F)
for n = 1, N1 do
  local cy, cx = centers[n][1], centers[n][2]
  local used = {}
  for i = 1, F do
    local p
    repeat
      p = (cy + torch.random(-2, 2)) * 28 + (cx + torch.random(-2, 2)) + 1
    until not used[p]
    used[p] = true; conn1[n][i] = p
  end
end
local conn2 = torch.LongTensor(N2, F)
local anchor2 = torch.LongTensor(N2)                 -- the layer-1 neuron each layer-2 neuron is centred on
for n = 1, N2 do
  local used = {}
  local anchor = torch.random(1, N1)
  anchor2[n] = anchor
  for i = 1, F do
    local p
    repeat
      if CONN == 'local' then p = math.max(1, math.min(N1, anchor + torch.random(-W2, W2)))
      else p = torch.random(1, N1) end
    until not used[p]
    used[p] = true; conn2[n][i] = p
  end
end

local T1 = torch.randn(N1, 16):mul(0.1)
local T2 = torch.randn(N2, 16):mul(0.1)
if saved then conn1, conn2, anchor2, T1, T2 = saved.conn1, saved.conn2, saved.anchor2, saved.T1, saved.T2 end
local POW = torch.FloatTensor{1, 2, 4, 8}

local function sgn(t) return t:ge(0):float():mul(2):add(-1) end

-- one LUT layer: inputs X (n x M, +-1), connections C (N x F), tables T (N x 16)
local function lut_layer(X, C, T)
  local n, N = X:size(1), C:size(1)
  local Xg  = X:index(2, C:view(-1)):view(n, N, F)
  local bits = Xg:gt(0):float()                                       -- n x N x F
  local idx = torch.mm(bits:view(n * N, F), POW:view(F, 1)):view(n, N)  -- 0..15
  local idxL = idx:long():add(1)
  local pre = T:view(1, N, 16):expand(n, N, 16):gather(3, idxL:view(n, N, 1)):view(n, N)
  return pre, bits, idx, idxL
end

local function forward(X)
  local pre1, b1, i1, l1 = lut_layer(X, conn1, T1)
  local h1 = sgn(pre1)
  local pre2, b2, i2, l2 = lut_layer(h1, conn2, T2)
  local h2 = sgn(pre2)
  local score = h2:view(X:size(1), NC, G):sum(3):view(X:size(1), NC)   -- +-1 sums
  return { pre1 = pre1, b1 = b1, i1 = i1, l1 = l1, h1 = h1, pre2 = pre2, b2 = b2, i2 = i2, l2 = l2, h2 = h2, score = score }
end

-- gradient of a LUT layer: tables, and inputs (multilinear extension: d/dx_i = (T[idx|i] - T[idx&~i]) / 2)
local function lut_backward(dpre, T, C, bits, idx, idxL, nIn)
  local n, N = dpre:size(1), C:size(1)
  local dT = torch.zeros(N, 16)
  for k = 0, 15 do dT:select(2, k + 1):copy(idx:eq(k):float():cmul(dpre):sum(1):view(N)) end
  local dX = nil
  if nIn then
    local g = torch.FloatTensor(n, N, F)
    local Te = T:view(1, N, 16):expand(n, N, 16)
    for i = 1, F do
      local bi = bits:select(3, i)
      local hi = (idx + (1 - bi) * 2 ^ (i - 1)):long():add(1)
      local lo = (idx - bi * 2 ^ (i - 1)):long():add(1)
      local d = (Te:gather(3, hi:view(n, N, 1)) - Te:gather(3, lo:view(n, N, 1))):view(n, N):mul(0.5)
      g:select(3, i):copy(d:cmul(dpre))
    end
    dX = torch.zeros(n, nIn)
    dX:indexAdd(2, C:view(-1), g:view(n, N * F))       -- NB: torch7 indexAdd returns the SOURCE, not self
  end
  return dT, dX
end

-- Adam on T1, T2
local params = { T1, T2 }
local st = {}
for i, p in ipairs(params) do st[i] = { m = p:clone():zero(), v = p:clone():zero() } end
local step = 0
local function adam(grads, lr)
  step = step + 1
  local c1, c2 = 1 - 0.9 ^ step, 1 - 0.999 ^ step
  for i, p in ipairs(params) do
    local s, g = st[i], grads[i]
    s.m:mul(0.9):add(0.1, g); s.v:mul(0.999):addcmul(0.001, g, g)
    p:add(-lr, (s.m / c1):cdiv(torch.sqrt(s.v / c2):add(1e-8)))
    p:clamp(-1, 1)
  end
end

local function predict(X)
  local out = torch.LongTensor(X:size(1))
  for s = 1, X:size(1), 1000 do
    local n = math.min(1000, X:size(1) - s + 1)
    local f = forward(X:narrow(1, s, n))
    local _, idx = f.score:max(2)                   -- lowest index wins ties
    out:narrow(1, s, n):copy(idx:view(-1):long() - 1)
  end
  return out
end

local timer = torch.Timer()
for ep = 1, (saved and 0 or EPOCHS) do
  local lr = 0.02 * 0.85 ^ (ep - 1)
  local perm = torch.randperm(NTR):long()
  local loss = 0
  for s = 1, NTR - B + 1, B do
    local idx = perm:narrow(1, s, B)
    local X, y = Xtr:index(1, idx), Ytr:index(1, idx)
    local f = forward(X)
    local z = f.score * SCALE
    local P = z:clone():add(-1, z:max(2):expandAs(z)):exp(); P:cdiv(P:sum(2):expandAs(P))
    local dz = P:clone()
    for i = 1, B do local c = y[i] + 1; loss = loss - math.log(math.max(P[i][c], 1e-12)); dz[i][c] = dz[i][c] - 1 end
    dz:div(B):mul(SCALE)
    local dh2 = dz:view(B, NC, 1):expand(B, NC, G):contiguous():view(B, N2)
    local dpre2 = dh2:cmul(torch.abs(f.pre2):le(1):float())
    local dT2, dh1 = lut_backward(dpre2, T2, conn2, f.b2, f.i2, f.l2, N1)
    local dpre1 = dh1:cmul(torch.abs(f.pre1):le(1):float())
    local dT1 = lut_backward(dpre1, T1, conn1, f.b1, f.i1, f.l1, nil)
    adam({ dT1, dT2 }, lr)
  end
  local acc = predict(Xte):eq(Yte):sum() / Xte:size(1)
  print(string.format('epoch %2d  lr %.4f  loss %.4f  test acc %.2f%%  (%.0f s)', ep, lr, loss / NTR, 100 * acc, timer:time().real))
  io.stdout:flush()
end

-- ---------------- export: the network as logic ----------------
os.execute('mkdir "' .. (OUT .. '/golden'):gsub('/', '\\') .. '" 2>nul')
if not saved then
  torch.save(OUT .. '/model.t7', { n1 = N1, n2 = N2, w2 = W2, conn = CONN, conn1 = conn1, conn2 = conn2, anchor2 = anchor2, T1 = T1, T2 = T2 })
end

-- Order of the layer-2 neurons inside each class group. A class score is the popcount of its
-- group, built as a tree of adders over neighbouring indices. With order=anchor the neurons of a
-- group are sorted by the position of their inputs, so the first adders of the tree join neurons
-- that sit close together on the chip. The score, and so the network's function, is the same.
if opt.order == 'anchor' or order_file then
  local c2, t2, a2 = conn2:clone(), T2:clone(), anchor2:clone()
  local given = order_file and dofile(order_file) or nil
  for c = 0, NC - 1 do
    local idx = {}
    if given then
      -- the file's order, checked to be the neurons of this class, each once
      local seen = {}
      assert(#given[c] == G, 'order file: class ' .. c .. ' has ' .. #given[c] .. ' neurons, expected ' .. G)
      for g = 1, G do
        local n = given[c][g]
        assert(n > c * G and n <= (c + 1) * G and not seen[n], 'order file: class ' .. c .. ' lists neuron ' .. tostring(n) .. ' wrongly')
        seen[n] = true; idx[g] = n
      end
    else
      for g = 1, G do idx[g] = c * G + g end
      table.sort(idx, function(a, b) if a2[a] ~= a2[b] then return a2[a] < a2[b] end; return a < b end)
    end
    for g = 1, G do
      conn2[c * G + g]:copy(c2[idx[g]]); T2[c * G + g]:copy(t2[idx[g]]); anchor2[c * G + g] = a2[idx[g]]
    end
  end
end
local pred = predict(Xte)
local acc = pred:eq(Yte):sum() / Xte:size(1)
print(string.format('LUT network: %.2f %% on the 10,000 test images. The hardware computes the same function.', 100 * acc))

local function tt_hex(T, n)
  local v = 0
  for k = 0, 15 do if T[n][k + 1] >= 0 then v = v + 2 ^ k end end
  return string.format("16'h%04X", v)
end

local L = {}
local function w(s) L[#L + 1] = s end
w('// GENERATED by sw/lua/train_lutnet.lua -- do not edit.')
w(string.format('// LUT-native MNIST network: %d -> %d LUT4 -> %d LUT4 -> %d classes (popcount of %d each).', NIN, N1, N2, NC, G))
w(string.format('// Test accuracy (10k MNIST): %.2f%%. Input bit j = (pixel j >= 128).', 100 * acc))
w('// Pipeline: x -> [L1 LUTs] -> reg h1 -> [L2 LUTs] -> reg h2 -> [popcounts] -> reg scores -> [argmax] -> reg digit')
w('module lutnet_gen (')
w('  input  logic       clk,')
w('  input  logic [783:0] x,')
w('  output logic [3:0] digit,')
w('  output logic [6:0] scores [10]')
w(');')
w(string.format('  logic [%d:0] h1, h1_q;', N1 - 1))
w(string.format('  logic [%d:0] h2, h2_q;', N2 - 1))
w('  // layer 1: each neuron is one LUT4 over 4 pixels')
for n = 1, N1 do
  local c = conn1[n]
  w(string.format('  localparam logic [15:0] T1_%d = %s; assign h1[%d] = T1_%d[{x[%d], x[%d], x[%d], x[%d]}];',
    n - 1, tt_hex(T1, n), n - 1, n - 1, c[4] - 1, c[3] - 1, c[2] - 1, c[1] - 1))
end
w('  always_ff @(posedge clk) h1_q <= h1;')
w('  // layer 2: each neuron is one LUT4 over 4 layer-1 outputs')
for n = 1, N2 do
  local c = conn2[n]
  w(string.format('  localparam logic [15:0] T2_%d = %s; assign h2[%d] = T2_%d[{h1_q[%d], h1_q[%d], h1_q[%d], h1_q[%d]}];',
    n - 1, tt_hex(T2, n), n - 1, n - 1, c[4] - 1, c[3] - 1, c[2] - 1, c[1] - 1))
end
w('  always_ff @(posedge clk) h2_q <= h2;')
w('  // class scores: popcount of each class group (adder tree)')
w('  function automatic logic [6:0] pc64(input logic [63:0] v);')
w('    logic [1:0] a [32]; logic [2:0] b [16]; logic [3:0] c [8]; logic [4:0] d [4]; logic [5:0] e [2];')
w('    for (int i = 0; i < 32; i++) a[i] = 2\'(v[2*i]) + 2\'(v[2*i+1]);')
w('    for (int i = 0; i < 16; i++) b[i] = 3\'(a[2*i]) + 3\'(a[2*i+1]);')
w('    for (int i = 0; i < 8;  i++) c[i] = 4\'(b[2*i]) + 4\'(b[2*i+1]);')
w('    for (int i = 0; i < 4;  i++) d[i] = 5\'(c[2*i]) + 5\'(c[2*i+1]);')
w('    for (int i = 0; i < 2;  i++) e[i] = 6\'(d[2*i]) + 6\'(d[2*i+1]);')
w('    return 7\'(e[0]) + 7\'(e[1]);')
w('  endfunction')
w('  always_ff @(posedge clk) begin')
for c = 0, NC - 1 do
  w(string.format("    scores[%d] <= pc64({%d'd0, h2_q[%d:%d]});", c, 64 - G, (c + 1) * G - 1, c * G))
end
w('  end')
w('  // argmax, lowest index wins ties')
w('  always_ff @(posedge clk) begin')
w('    logic [3:0] best; best = 4\'d0;')
w('    for (int c = 1; c < 10; c++) if (scores[c] > scores[best]) best = 4\'(c);')
w('    digit <= best;')
w('  end')
w('endmodule')
local f = assert(io.open(OUT .. '/lutnet_gen.sv', 'w')); f:write(table.concat(L, '\n'), '\n'); f:close()

f = assert(io.open(OUT .. '/golden/pred_all.txt', 'w'))
for i = 1, pred:size(1) do f:write(tostring(pred[i]), '\n') end
f:close()
f = assert(io.open(OUT .. '/manifest.txt', 'w'))
f:write(string.format('n1 = %d\nn2 = %d\nfan_in = %d\ngroup = %d\nw2 = %d\norder = %s\ntest_acc = %.4f\nlatency_cycles = 4\n', N1, N2, F, G, W2, order_file and 'file' or opt.order, acc))
f:close()
print('exported ' .. OUT .. '/lutnet_gen.sv')
