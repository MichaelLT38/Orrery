-- Writes labs/08-popcount-order/network.lua: the wiring of the published table network, read
-- from its saved model. Needs the Torch build:
--
--   luajit tools/torch.lua instructor/08-popcount-order/make_data.lua      (from the repository root)
require 'torch'
local m = torch.load('model/lutnet_local/model.t7')
local G = m.n2 / 10
local t = { '-- The wiring of the table network of model/lutnet_local, for lab 8.',
            '-- Written by instructor/08-popcount-order/make_data.lua from the saved model. Do not edit.',
            'return {',
            string.format('  n1 = %d, n2 = %d, group = %d,', m.n1, m.n2, G),
            '  -- pos1[n]: where first-layer neuron n looks in the image, as the mean row and the mean column',
            '  -- of its four pixels (rows and columns count from 0)',
            '  pos1 = {' }
local line = {}
for n = 1, m.n1 do
  local r, c = 0, 0
  for i = 1, 4 do
    local p = m.conn1[n][i] - 1
    r, c = r + math.floor(p / 28), c + p % 28
  end
  line[#line + 1] = string.format('{%.2f,%.2f}', r / 4, c / 4)
  if #line == 8 or n == m.n1 then t[#t + 1] = '    ' .. table.concat(line, ', ') .. ','; line = {} end
end
t[#t + 1] = '  },'
t[#t + 1] = '  -- conn2[m]: the four first-layer neurons that second-layer neuron m reads. The neurons are in'
t[#t + 1] = '  -- the order in which training created them. Neuron m belongs to class floor((m - 1) / group).'
t[#t + 1] = '  conn2 = {'
for n = 1, m.n2 do
  line[#line + 1] = string.format('{%d,%d,%d,%d}', m.conn2[n][1], m.conn2[n][2], m.conn2[n][3], m.conn2[n][4])
  if #line == 6 or n == m.n2 then t[#t + 1] = '    ' .. table.concat(line, ', ') .. ','; line = {} end
end
t[#t + 1] = '  },'
t[#t + 1] = '  -- anchor2[m]: the first-layer neuron on which second-layer neuron m is centred'
t[#t + 1] = '  anchor2 = {'
for n = 1, m.n2 do
  line[#line + 1] = tostring(m.anchor2[n])
  if #line == 20 or n == m.n2 then t[#t + 1] = '    ' .. table.concat(line, ', ') .. ','; line = {} end
end
t[#t + 1] = '  },'
t[#t + 1] = '}'
local f = assert(io.open('labs/08-popcount-order/network.lua', 'wb')); f:write(table.concat(t, '\n'), '\n'); f:close()
print('written labs/08-popcount-order/network.lua')
