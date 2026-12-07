-- Quantize the float MLP (train_mlp.lua) to the hardware's INT8 arithmetic, evaluate the
-- integer model on the full MNIST test set with that arithmetic, and export the model files and
-- per-layer reference values.
--
--   luajit quantize_mlp.lua [dir=model/mlp] [n_golden=200]
--
-- Scheme (docs/spec/v2-contract.md, section 5):
--   x_q   = pixel >> 1                         scale S_X = 2/255
--   W_q   = round(W / S_W), S_W = max|W|/127   (per tensor, symmetric)
--   b_q   = round(b / (S_W * S_in))            bias at the scale of the sum
--   s     = smallest shift that keeps the calibration range inside int8
--   p     = b_q + 2^(s-1)                      start value of the sum: bias plus the rounding constant
--   sum   = p + sum of W_q * x_q               exact
--   y_q   = saturate(sum >> s), ReLU on layer 1
-- The exporter also proves how many bits a sum can need (acc_bits): every partial sum of an
-- output is bounded by |p| + X * sum|W_q|, with X the largest input magnitude.
-- Output files (all in dir):
--   weights.bin  64-bit rows, lane L = byte L; layer 1 rows 0..6271, layer 2 rows 6272..6399
--   params.bin   256 x int32 little-endian start values; layer 1 at 0..63, layer 2 at 64..73
--   manifest.txt key = value
--   golden/      x.bin, l1_acc.txt, l1_out.txt, l2_acc.txt, l2_out.txt, pred.txt, labels.txt
--                (the _acc files hold the sums, start value included, as the trace memory does)
require 'torch'
local bit   = require 'bit'
local mnist = require 'mnist'
local spec  = require 'spec.orrery'      -- instruction layouts and the flash image header

local DIR = arg[1] or require('mnist').root .. '/model/mlp'
local NG  = tonumber(arg[2] or 200)
local SX  = mnist.INPUT_SCALE

local m = torch.load(DIR .. '/float.t7')
local W1, b1, W2, b2 = m.W1:double(), m.b1:double(), m.W2:double(), m.b2:double()
local H, NIN, NOUT = W1:size(1), W1:size(2), W2:size(1)

local function qweights(W)
  local s = torch.abs(W):max() / 127
  return torch.round(W / s):clamp(-128, 127):int(), s
end
local W1q, sw1 = qweights(W1)
local W2q, sw2 = qweights(W2)

-- calibration: float ranges on 5000 training images
local Xc  = mnist.quantized_input(mnist.images('train', 5000)):double() * SX
local nC  = Xc:size(1)
local Hc  = torch.mm(Xc, W1:t()):add(b1:view(1, H):expand(nC, H)):cmax(0)
local hmax = Hc:max()
local function log2(v) return math.log(v) / math.log(2) end
local s1  = math.max(1, math.ceil(log2(hmax / (127 * sw1 * SX))))
local sh  = sw1 * SX * 2 ^ s1                                -- scale of the int8 hidden layer
local Zc  = torch.mm(Hc, W2:t()):add(b2:view(1, NOUT):expand(nC, NOUT))
local zmax = torch.abs(Zc):max()
local s2  = math.max(1, math.ceil(log2(zmax / (127 * sw2 * sh))))
local b1q = torch.round(b1 / (sw1 * SX)):int()
local b2q = torch.round(b2 / (sw2 * sh)):int()
-- start values: the rounding constant goes in with the bias, so the hardware only shifts
local function start_values(bq, s) return s > 0 and bq + 2 ^ (s - 1) or bq:clone() end
local p1q, p2q = start_values(b1q, s1), start_values(b2q, s2)

-- Accumulator width. Layer 1 reads pixels >> 1 and layer 2 reads ReLU outputs, so no input is
-- larger than 127. B bounds every partial sum of an output, whatever the order of the additions.
local function bound(Wq, pq, X)
  return (torch.abs(Wq:double()):sum(2):view(-1) * X + torch.abs(pq:double())):max()
end
local function signed_bits(B) local n = 1; while 2 ^ (n - 1) - 1 < B do n = n + 1 end; return n end
local B1, B2 = bound(W1q, p1q, 127), bound(W2q, p2q, 127)
local acc_bits = math.max(signed_bits(B1), signed_bits(B2))
assert(acc_bits <= 32, 'this model needs ' .. acc_bits .. '-bit accumulators; the hardware has at most 32')

-- 16-bit accumulator (the width of the MAC16's own accumulators in its dual 8x8 mode): two's
-- complement wraps, so it holds the exact sum modulo 2^16, sign-extended. Computed in double (exact).
local function wrap16(t)
  local d = t:double()
  return (d - torch.floor((d + 32768) / 65536) * 65536):int()
end

-- integer forward pass = the hardware's arithmetic (acc16: emulate 16-bit accumulators)
local function int_forward(xq, acc16)
  local n    = xq:size(1)
  local acc1 = torch.mm(xq, W1q:t()) + p1q:view(1, H):expand(n, H)
  if acc16 then acc1 = wrap16(acc1) end
  local y1   = torch.arshift(acc1, s1):clamp(-128, 127):cmax(0)
  local acc2 = torch.mm(y1, W2q:t()) + p2q:view(1, NOUT):expand(n, NOUT)
  if acc16 then acc2 = wrap16(acc2) end
  local y2   = torch.arshift(acc2, s2):clamp(-128, 127)
  local _, idx = y2:max(2)                                   -- lowest index wins ties (pinned in Torch)
  return acc1, y1, acc2, y2, idx:view(-1):long() - 1
end

local function float_pred(x)
  local n = x:size(1)
  local h = torch.mm(x, W1:t()):add(b1:view(1, H):expand(n, H)):cmax(0)
  local z = torch.mm(h, W2:t()):add(b2:view(1, NOUT):expand(n, NOUT))
  local _, idx = z:max(2)
  return idx:view(-1):long() - 1
end

local imgs   = mnist.images('t10k')
local labels = mnist.labels('t10k'):long()
local xq     = mnist.quantized_input(imgs)
local N      = xq:size(1)
local acc1, y1, acc2, y2, pred = int_forward(xq)
local fpred  = float_pred(xq:double() * SX)
local int_acc   = pred:eq(labels):sum() / N
local float_acc = fpred:eq(labels):sum() / N
local agree     = pred:eq(fpred):sum() / N
local sat1 = y1:eq(127):sum()
print(string.format('float %.2f%%  int8 %.2f%%  (agree %.2f%%)  s1=%d s2=%d  hidden saturations=%d',
  100 * float_acc, 100 * int_acc, 100 * agree, s1, s2, sat1))
-- the overflow lesson: the same model with 16-bit accumulators
local _, _, _, _, pred16 = int_forward(xq, true)
local acc16_acc = pred16:eq(labels):sum() / N
local function outside16(t) return (t:gt(32767):sum() + t:lt(-32768):sum()) / t:nElement() end
print(string.format('16-bit accumulators: %.2f%% correct. Exact sums outside int16: layer 1 %.1f%% (|max| %d), layer 2 %.1f%% (|max| %d)',
  100 * acc16_acc, 100 * outside16(acc1), torch.abs(acc1):max(), 100 * outside16(acc2), torch.abs(acc2):max()))
print(string.format('accumulator width: %d bits proven (bounds %d and %d); largest sum on the test set %d',
  acc_bits, B1, B2, math.max(torch.abs(acc1):max(), torch.abs(acc2):max())))

-- ---------------- export ----------------
os.execute('mkdir "' .. (DIR .. '/golden'):gsub('/', '\\') .. '" 2>nul')

local function lane_rows(Wq, n_out, n_in, buf)
  local groups = math.ceil(n_out / 8)
  for g = 0, groups - 1 do
    for i = 1, n_in do
      for L = 0, 7 do
        local o = g * 8 + L
        buf[#buf + 1] = string.char(bit.band(o < n_out and Wq[o + 1][i] or 0, 255))
      end
    end
  end
  return groups
end

local rows = {}
local G1 = lane_rows(W1q, H, NIN, rows)
local W_BASE2 = G1 * NIN
local G2 = lane_rows(W2q, NOUT, H, rows)
local f = assert(io.open(DIR .. '/weights.bin', 'wb')); f:write(table.concat(rows)); f:close()

local function le32(v)
  return string.char(bit.band(v, 255), bit.band(bit.rshift(v, 8), 255),
                     bit.band(bit.rshift(v, 16), 255), bit.band(bit.rshift(v, 24), 255))
end
local PARAM_BASE2 = 64
local params = {}
for k = 0, 255 do
  local v = 0
  if k < H then v = p1q[k + 1]
  elseif k >= PARAM_BASE2 and k < PARAM_BASE2 + NOUT then v = p2q[k - PARAM_BASE2 + 1] end
  params[#params + 1] = le32(v)
end
f = assert(io.open(DIR .. '/params.bin', 'wb')); f:write(table.concat(params)); f:close()

f = assert(io.open(DIR .. '/manifest.txt', 'w'))
local kv = {
  { 'layers', 2 },
  { 'l1_n_in', NIN }, { 'l1_n_out', H },    { 'l1_groups', G1 }, { 'l1_w_base', 0 },       { 'l1_param_base', 0 },           { 'l1_shift', s1 }, { 'l1_relu', 1 },
  { 'l2_n_in', H },   { 'l2_n_out', NOUT }, { 'l2_groups', G2 }, { 'l2_w_base', W_BASE2 }, { 'l2_param_base', PARAM_BASE2 }, { 'l2_shift', s2 }, { 'l2_relu', 0 },
  { 'acc_bits', acc_bits },
  { 'scale_x', SX }, { 'scale_w1', sw1 }, { 'scale_h', sh }, { 'scale_w2', sw2 },
  { 'float_test_acc', float_acc }, { 'int8_test_acc', int_acc }, { 'int8_float_agree', agree },
  { 'n_golden', math.min(NG, N) },
  { 'dual_pc', 8 }, { 'acc16_pc', 16 }, { 'acc16_test_acc', acc16_acc }, { 'stream_pc', 24 },
}
for _, p in ipairs(kv) do f:write(p[1], ' = ', tostring(p[2]), '\n') end
f:close()

-- ---------------- the program ----------------
-- Instructions are assembled from the interface definition (spec/orrery.lua), so this file holds
-- no byte layout. Four programs share the program memory:
--   pc 0    one image:  hidden = relu((p1 + W1 x) >> s1); logits = (p2 + W2 hidden) >> s2; ARGMAX
--   pc 8    two images in one pass (dual 8x8 mode). Image 1 is in buffer A and image 2 in buffer B.
--           The first layer reads offset 0 and writes offset 1024 of both buffers; the second,
--           with flip, reads 1024 and writes 0. RESULT = {digit 1, digit 2}.
--   pc 16   the same with the acc16 flag: what 16-bit accumulators would compute
--   pc 24   one image read from the input staging buffer (streaming)
local A, B, STAGE = 1, 2, 3
local HALT = spec.assemble('HALT')
local function layer1(src, flags)
  local f = { src = src, dst = B, relu = 1, shift = s1, n_in = NIN, w_row = 0, n_groups = G1, param_base = 0 }
  for k, v in pairs(flags or {}) do f[k] = v end
  return spec.assemble('MATVEC', f)
end
local function layer2(flags)
  local f = { src = B, dst = A, shift = s2, n_in = H, w_row = W_BASE2, n_groups = G2, param_base = PARAM_BASE2 }
  for k, v in pairs(flags or {}) do f[k] = v end
  return spec.assemble('MATVEC', f)
end
local function argmax(buf) return spec.assemble('ARGMAX', { src = buf, length = NOUT }) end
local function dual_prog(acc16)
  return layer1(A, { dual = 1, acc16 = acc16 }) .. layer2{ dual = 1, flip = 1, acc16 = acc16 }
      .. argmax(A) .. argmax(B) .. HALT
end
local prog = layer1(A) .. layer2() .. argmax(A) .. HALT .. string.rep(HALT, 4)      -- pc 0
          .. dual_prog(0) .. string.rep(HALT, 3)                                    -- pc 8
          .. dual_prog(1) .. string.rep(HALT, 3)                                    -- pc 16
          .. layer1(STAGE) .. layer2() .. argmax(A) .. HALT                         -- pc 24
f = assert(io.open(DIR .. '/program.bin', 'wb')); f:write(prog); f:close()

-- flash image for the boot loader (rtl/npu/boot_unit.sv): header, weights, start values, program,
-- then N_SELFTEST test images, each followed by the prediction of the integer model
local N_SELFTEST = 100
do
  local hdr = spec.flash_header{ acc_bits = acc_bits, weights_len = #rows, params_len = #params * 4,
                                 program_len = #prog, n_test = N_SELFTEST, image_bytes = NIN }
  local parts = { hdr, table.concat(rows), table.concat(params), prog }
  for i = 1, N_SELFTEST do
    local px = {}
    for k = 1, NIN do px[k] = string.char(xq[i][k]) end
    parts[#parts + 1] = table.concat(px) .. string.char(pred[i])
  end
  local fh = assert(io.open(DIR .. '/flash_model.bin', 'wb')); fh:write(table.concat(parts)); fh:close()
end

-- predictions of the integer model for the whole test set (for the FPGA full-test-set run)
f = assert(io.open(DIR .. '/golden/pred_all.txt', 'w'))
for i = 1, N do f:write(tostring(pred[i]), '\n') end
f:close()
f = assert(io.open(DIR .. '/golden/pred_acc16_all.txt', 'w'))   -- the same with 16-bit accumulators
for i = 1, N do f:write(tostring(pred16[i]), '\n') end
f:close()

NG = math.min(NG, N)
local function write_rows(path, t, cols)
  local fh = assert(io.open(path, 'w'))
  for i = 1, NG do
    local r = {}
    for c = 1, cols do r[c] = tostring(t[i][c]) end
    fh:write(table.concat(r, ' '), '\n')
  end
  fh:close()
end
local xb = {}
for i = 1, NG do for k = 1, NIN do xb[#xb + 1] = string.char(xq[i][k]) end end
f = assert(io.open(DIR .. '/golden/x.bin', 'wb')); f:write(table.concat(xb)); f:close()
write_rows(DIR .. '/golden/l1_acc.txt', acc1, H)
write_rows(DIR .. '/golden/l1_out.txt', y1, H)
write_rows(DIR .. '/golden/l2_acc.txt', acc2, NOUT)
write_rows(DIR .. '/golden/l2_out.txt', y2, NOUT)
local fp = assert(io.open(DIR .. '/golden/pred.txt', 'w'))
local fl = assert(io.open(DIR .. '/golden/labels.txt', 'w'))
for i = 1, NG do fp:write(tostring(pred[i]), '\n'); fl:write(tostring(labels[i]), '\n') end
fp:close(); fl:close()

print(string.format('exported %s: %d weight rows (%d bytes), start values, manifest, %d golden images',
  DIR, #rows / 8, #rows, NG))
