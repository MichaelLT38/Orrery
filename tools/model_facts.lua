-- Model facts for the manual: reads each model's manifest.txt and writes LaTeX macros, so that
-- accuracies, shifts and sizes in the text are never typed by hand.
--
--   luajit tools/model_facts.lua [--tex manual/generated/models.tex]
--
-- Run from the repository root.
local function slurp(p) local f = assert(io.open(p, 'rb'), 'cannot read ' .. p); local s = f:read('*a'); f:close(); return s end
local function manifest(dir)
  local m = {}
  for k, v in slurp(dir .. '/manifest.txt'):gmatch('([%w_]+)%s*=%s*([^\r\n]+)') do m[k] = tonumber(v) or v end
  return m
end
local mlp, cnn, bnn, lut = manifest('model/mlp'), manifest('model/cnn'), manifest('model/bnn'), manifest('model/lutnet_local')

local function pct(v) return string.format('%.2f', 100 * v) end
local facts = {
  -- INT8 MLP
  { 'MlpInputs', mlp.l1_n_in }, { 'MlpHidden', mlp.l1_n_out }, { 'MlpOutputs', mlp.l2_n_out },
  { 'MlpMacs', mlp.l1_n_in * mlp.l1_n_out + mlp.l2_n_in * mlp.l2_n_out },
  { 'MlpShiftOne', mlp.l1_shift }, { 'MlpShiftTwo', mlp.l2_shift },
  { 'MlpFloatAcc', pct(mlp.float_test_acc) }, { 'MlpIntAcc', pct(mlp.int8_test_acc) },
  { 'MlpAgree', pct(mlp.int8_float_agree) }, { 'MlpAccSixteenAcc', pct(mlp.acc16_test_acc) },
  { 'MlpScaleW', string.format('%.5f', mlp.scale_w1) }, { 'MlpScaleX', string.format('%.5f', mlp.scale_x) },
  { 'MlpAccBits', mlp.acc_bits }, { 'MlpGroupsOne', mlp.l1_groups }, { 'MlpGroupsTwo', mlp.l2_groups },
  { 'MlpRowsOne', mlp.l1_groups * mlp.l1_n_in }, { 'MlpRowsTwo', mlp.l2_groups * mlp.l2_n_in },
  { 'MlpWeightRows', mlp.l1_groups * mlp.l1_n_in + mlp.l2_groups * mlp.l2_n_in },
  { 'MlpRowsPct', string.format('%.0f', 100 * (mlp.l1_groups * mlp.l1_n_in + mlp.l2_groups * mlp.l2_n_in) / 16384) },
  { 'CnnWeightRows', cnn.w_fc + 2 * cnn.pooled },
  { 'CnnRowsPct', string.format('%.0f', 100 * (cnn.w_fc + 2 * cnn.pooled) / 16384) },
  { 'BnnRowsPct', string.format('%.0f', 100 * (bnn.n_hidden * bnn.rows1 + bnn.n_out * bnn.rows2) / 16384) },
  -- CNN
  { 'CnnFloatAcc', pct(cnn.float_test_acc) }, { 'CnnIntAcc', pct(cnn.int8_test_acc) },
  { 'CnnShiftOne', cnn.s1 }, { 'CnnShiftTwo', cnn.s2 }, { 'CnnPooled', cnn.pooled },
  { 'CnnChannels', cnn.conv_channels }, { 'CnnAccBits', cnn.acc_bits },
  { 'CnnConvWeights', cnn.conv_channels * 9 }, { 'CnnFcWeights', cnn.pooled * 10 },
  { 'CnnMacs', 26 * 26 * 9 * cnn.conv_channels + cnn.pooled * 10 },
  -- BNN
  { 'BnnInputs', bnn.n_in }, { 'BnnHidden', bnn.n_hidden }, { 'BnnOutputs', bnn.n_out },
  { 'BnnRowsOne', bnn.rows1 }, { 'BnnRowsTwo', bnn.rows2 },
  { 'BnnPadOne', 64 * bnn.rows1 - bnn.n_in }, { 'BnnBitsOne', 64 * bnn.rows1 },
  { 'BnnWeightRows', bnn.n_hidden * bnn.rows1 + bnn.n_out * bnn.rows2 },
  { 'BnnWeightBytes', 8 * (bnn.n_hidden * bnn.rows1 + bnn.n_out * bnn.rows2) },
  { 'BnnOffsetOne', bnn.n_in + 2 * (64 * bnn.rows1 - bnn.n_in) },
  { 'BnnFloatAcc', pct(bnn.float_test_acc) }, { 'BnnIntAcc', pct(bnn.int_test_acc) },
  -- LUT network
  { 'LutLayerOne', lut.n1 }, { 'LutLayerTwo', lut.n2 }, { 'LutAcc', pct(lut.test_acc) },
  { 'LutGroup', lut.group }, { 'LutWindow', lut.w2 }, { 'LutFanIn', lut.fan_in },
  { 'LutInRows', lut.in_rows }, { 'LutInCols', lut.in_cols }, { 'LutInBits', lut.in_rows * lut.in_cols },
  { 'LutInBytes', math.ceil(lut.in_rows * lut.in_cols / 8) }, { 'LutBorder', 784 - lut.in_rows * lut.in_cols },
  { 'LutTables', lut.n1 + lut.n2 }, { 'LutTableBits', 16 * (lut.n1 + lut.n2) },
}

-- Facts that are computed from the exported model files.
local function s8(b) return b >= 128 and b - 256 or b end
local function i32(s, k)                       -- signed little-endian word k of a file
  local a, b, c, d = s:byte(4 * k + 1, 4 * k + 4)
  local v = ((d * 256 + c) * 256 + b) * 256 + a
  return v >= 2147483648 and v - 4294967296 or v
end
local function signed_bits(B) return 1 + math.ceil(math.log(B + 1) / math.log(2)) end
do
  -- CNN: the accumulator bound |start| + 127 * sum|w| of each layer (the same rule as tools/acc_bound.lua)
  local w, p = slurp('model/cnn/weights.bin'), slurp('model/cnn/params.bin')
  local conv, fc, fc_l1 = 0, 0, 0
  for c = 0, cnn.conv_channels - 1 do
    local l1 = 0
    for t = 0, 8 do l1 = l1 + math.abs(s8(w:byte(8 * (cnn.w_conv + t) + c + 1))) end
    conv = math.max(conv, math.abs(i32(p, cnn.p_conv + c)) + 127 * l1)
  end
  for o = 0, 9 do
    local row0, lane, l1 = cnn.w_fc + math.floor(o / 8) * cnn.pooled, o % 8, 0
    for i = 0, cnn.pooled - 1 do l1 = l1 + math.abs(s8(w:byte(8 * (row0 + i) + lane + 1))) end
    fc = math.max(fc, math.abs(i32(p, cnn.p_fc + o)) + 127 * l1)
    fc_l1 = math.max(fc_l1, l1)
  end
  facts[#facts + 1] = { 'CnnBoundConv', conv };  facts[#facts + 1] = { 'CnnBoundConvBits', signed_bits(conv) }
  facts[#facts + 1] = { 'CnnBoundFc', fc };      facts[#facts + 1] = { 'CnnBoundFcBits', signed_bits(fc) }
  facts[#facts + 1] = { 'CnnFcSumAbsW', fc_l1 }
  facts[#facts + 1] = { 'CnnBlindFc', cnn.pooled * 127 * 127 }; facts[#facts + 1] = { 'CnnBlindFcBits', signed_bits(cnn.pooled * 127 * 127) }
  -- the flash image of the perceptron: its size and the number of self-test records in it
  do
    local image = slurp('model/mlp/flash_model.bin')
    local sections = #slurp('model/mlp/weights.bin') + #slurp('model/mlp/params.bin') + #slurp('model/mlp/program.bin')
    local tests = (#image - 32 - sections) / 785             -- an image of 784 bytes and the expected result
    assert(tests == math.floor(tests), 'model/mlp/flash_model.bin: the self-test records do not fill the rest of the file')
    facts[#facts + 1] = { 'MlpFlashBytes', #image }; facts[#facts + 1] = { 'MlpSelfTests', tests }
    facts[#facts + 1] = { 'MlpFlashModelBytes', 32 + sections }
  end
  -- BNN: the range of the hidden layer's thresholds and of the output biases
  local t = slurp('model/bnn/thresholds.bin')
  local lo, hi = math.huge, -math.huge
  for n = 0, bnn.n_hidden - 1 do local v = i32(t, n); lo, hi = math.min(lo, v), math.max(hi, v) end
  facts[#facts + 1] = { 'BnnThrMin', lo }; facts[#facts + 1] = { 'BnnThrMax', hi }
  lo, hi = math.huge, -math.huge
  for c = 0, bnn.n_out - 1 do local v = i32(t, bnn.thr_base2 - bnn.thr_base1 + c); lo, hi = math.min(lo, v), math.max(hi, v) end
  facts[#facts + 1] = { 'BnnBiasMin', lo }; facts[#facts + 1] = { 'BnnBiasMax', hi }
end

for _, f in ipairs(facts) do print(string.format('%-18s %s', f[1], tostring(f[2]))) end
local tex
for i = 1, #arg do if arg[i] == '--tex' then tex = arg[i + 1] end end
if tex then
  local t = { '% GENERATED by tools/model_facts.lua from the model manifests. Do not edit.' }
  for _, f in ipairs(facts) do t[#t + 1] = string.format('\\newcommand{\\%s}{%s}', f[1], tostring(f[2])) end
  local out = assert(io.open(tex, 'wb')); out:write(table.concat(t, '\n'), '\n'); out:close()
  print('written ' .. tex)
end
