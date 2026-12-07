-- Writes the data of lab 3 from the exported perceptron and the MNIST test set, and prints the
-- answers for instructor/03-zero-skipping/answers.lua (seal them with: luajit tools/lab.lua 3 --seal).
--
--   luajit instructor/03-zero-skipping/make_data.lua        (from the repository root)
--
-- labs/03-zero-skipping/activations.lua   the inputs of both layers for the first 100 test images
-- labs/03-zero-skipping/expected.lua      the clocks that the solution computes, for the check
package.path = './host/?.lua;./?.lua;' .. package.path
local O     = dofile('tools/orrery.lua')
local mnist = require 'orrery.mnist'
local ref   = require 'orrery.refmodel'
local lab, sol = 'labs/03-zero-skipping', 'instructor/03-zero-skipping'
local N = 100

local m, set = ref.load('int8', 'model/mlp'), mnist.test_set('.')
local images, lines = {}, {}
for k = 0, N - 1 do
  m:predict(set.pixels + k * mnist.IMAGE_BYTES)
  local x, h, xs, hs = {}, {}, {}, {}
  for i = 0, 783 do x[i] = m.x[i]; xs[#xs + 1] = string.format('%02x', m.x[i]) end
  for i = 0, 63  do h[i] = m.h[i]; hs[#hs + 1] = string.format('%02x', m.h[i]) end
  images[#images + 1] = { x = x, h = h }
  lines[#lines + 1] = string.format('  { x = "%s",\n    h = "%s" },', table.concat(xs), table.concat(hs))
end

O.spit(lab .. '/activations.lua', table.concat({
  '-- The inputs of the two layers of the exported perceptron (model/mlp) for the first ' .. N .. ' test',
  '-- images of MNIST: x is the image as the chip receives it, 784 values of 0 to 127, and h is the',
  '-- output of the first layer after its ReLU, 64 values of 0 to 127.',
  '-- Written by instructor/03-zero-skipping/make_data.lua. Do not edit.',
  '--',
  '--   local images = dofile(\'activations.lua\')',
  '--   images[1].x[0] .. images[1].x[783]     the first image; the indexes of x and h start at 0',
  '--   images[1].h[0] .. images[1].h[63]',
  'local packed = {',
  table.concat(lines, '\n'),
  '}',
  'local images = {}',
  'for k, p in ipairs(packed) do',
  '  local x, h = {}, {}',
  '  for i = 0, #p.x / 2 - 1 do x[i] = tonumber(p.x:sub(2 * i + 1, 2 * i + 2), 16) end',
  '  for i = 0, #p.h / 2 - 1 do h[i] = tonumber(p.h:sub(2 * i + 1, 2 * i + 2), 16) end',
  '  images[k] = { x = x, h = h }',
  'end',
  'return images',
}, '\n') .. '\n')

-- the solution on the data, and on a few layers that the check uses
local C = dofile(sol .. '/clocks.lua')
local test_layer = dofile(lab .. '/layers.lua')
local t = { '-- Expected results of lab 3, written by instructor/03-zero-skipping/make_data.lua. Do not edit.', 'return {', '  layers = {' }
local row = {}
for seed = 1, 12 do local v, n_in, groups = test_layer(seed); row[#row + 1] = tostring(C.layer(v, n_in, groups)) end
t[#t + 1] = '    ' .. table.concat(row, ', ') .. ','
t[#t + 1] = '  },'
t[#t + 1] = '  images = {'
local sum, worst, zx, zh = 0, 0, 0, 0
row = {}
for k, im in ipairs(images) do
  local c = C.image(im.x, im.h)
  sum = sum + c; worst = math.max(worst, c)
  for i = 0, 783 do if im.x[i] == 0 then zx = zx + 1 end end
  for i = 0, 63 do if im.h[i] == 0 then zh = zh + 1 end end
  row[#row + 1] = tostring(c)
  if #row == 20 or k == #images then t[#t + 1] = '    ' .. table.concat(row, ', ') .. ','; row = {} end
end
t[#t + 1] = '  },'
t[#t + 1] = '}'
O.spit(lab .. '/expected.lua', table.concat(t, '\n') .. '\n')
print('written ' .. lab .. '/activations.lua and expected.lua')

local mean = math.floor(sum / N + 0.5)
print(string.format('zero_percent_input  = %.1f', 100 * zx / (784 * N)))
print(string.format('zero_percent_hidden = %.1f', 100 * zh / (64 * N)))
print(string.format('mean_clocks         = %d', mean))
print(string.format('worst_clocks        = %d', worst))
print(string.format('speedup             = %.1f', 6610 / mean))
