-- Writes labs/01-accumulator-bound/expected.lua from the solution, and prints the three answers
-- for instructor/01-accumulator-bound/answers.lua (seal them with: luajit tools/lab.lua 1 --seal).
--
--   luajit instructor/01-accumulator-bound/make_expected.lua        (from the repository root)
local O = dofile('tools/orrery.lua')
local lab, sol = 'labs/01-accumulator-bound', 'instructor/01-accumulator-bound'
local M = dofile(sol .. '/bound.lua')
local make_layer = dofile(lab .. '/layers.lua')
local models = dofile(lab .. '/models.lua')

local t = { '-- Expected results of lab 1, written by instructor/01-accumulator-bound/make_expected.lua. Do not edit.', 'return {', '  layers = {' }
for seed = 1, 12 do
  local layer, X = make_layer(seed)
  local B, bits = M.proven(layer, X)
  local lo, hi, rbits = M.final_range(layer, X)
  t[#t + 1] = string.format('    { B = %d, bits = %d, lo = %d, hi = %d, rbits = %d },', B, bits, lo, hi, rbits)
end
t[#t + 1] = '  },'

local function model_bits(a, b)
  local _, n1 = M.proven(a, 127)
  local _, n2 = M.proven(b, 127)
  return math.max(n1, n2)
end
local shape = { n_in = 4096, n_out = 1, w = function() return 127 end, start = function() return 0 end }
local answers = {
  perceptron_bits = model_bits(models.perceptron('.')),
  cnn_bits        = model_bits(models.cnn('.')),
  shape_4096_bits = select(2, M.proven(shape, 127)),
}
for _, name in ipairs{ 'perceptron_bits', 'cnn_bits', 'shape_4096_bits' } do print(name, answers[name]) end
t[#t + 1] = '}'
O.spit(lab .. '/expected.lua', table.concat(t, '\n') .. '\n')
print('written ' .. lab .. '/expected.lua')
