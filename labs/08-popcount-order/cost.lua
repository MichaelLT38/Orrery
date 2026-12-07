-- The wiring cost of an order of the neurons of a class, for lab 8.
--
--   local cost = dofile('cost.lua')
--   local net  = dofile('network.lua')
--   cost.position(net, m)        row, column of second-layer neuron m: the mean of the positions
--                                of the four first-layer neurons it reads
--   cost.class_neurons(net, c)   the neurons of class c (0 to 9) in the order of creation
--   cost.by_anchor(net, c)       the same neurons sorted by their anchor: the published order
--   cost.of_class(net, list)     the cost of one class whose neurons enter the adder tree in the
--                                order of `list`
--   cost.total(net, orders)      the sum over the ten classes; orders[c] is the list of class c
--
-- The adder tree (function pc64 in model/lutnet_local/lutnet_gen.sv) has 64 leaves. Leaf k is
-- the neuron list[k + 1], and the leaves beyond the last neuron are constant zeros. Level 1 adds
-- leaves 0 and 1, leaves 2 and 3, and so on. Level 2 adds the results of level 1 in pairs, and
-- so on up to the root.
--
-- The cost of an adder is the distance between the centre of the neurons under its left input
-- and the centre of the neurons under its right input, as the difference of the rows plus the
-- difference of the columns. An adder with no neuron under one of its inputs costs nothing. The
-- cost of a class is the sum over the adders of its tree. It stands for the length of the wires
-- that the placer has to bridge.
local M = {}

function M.position(net, m)
  local r, c = 0, 0
  for _, n in ipairs(net.conn2[m]) do r, c = r + net.pos1[n][1], c + net.pos1[n][2] end
  return r / 4, c / 4
end

function M.class_neurons(net, c)
  local t = {}
  for k = 1, net.group do t[k] = c * net.group + k end
  return t
end

function M.by_anchor(net, c)
  local t = M.class_neurons(net, c)
  table.sort(t, function(a, b)
    if net.anchor2[a] ~= net.anchor2[b] then return net.anchor2[a] < net.anchor2[b] end
    return a < b
  end)
  return t
end

-- count, sum of rows, sum of columns and cost of the subtree over leaves lo .. lo + size - 1
local function subtree(pos, lo, size)
  if size == 1 then
    local p = pos[lo + 1]
    if p then return 1, p[1], p[2], 0 end
    return 0, 0, 0, 0
  end
  local half = size / 2
  local n1, r1, c1, k1 = subtree(pos, lo, half)
  local n2, r2, c2, k2 = subtree(pos, lo + half, half)
  local k = k1 + k2
  if n1 > 0 and n2 > 0 then k = k + math.abs(r1 / n1 - r2 / n2) + math.abs(c1 / n1 - c2 / n2) end
  return n1 + n2, r1 + r2, c1 + c2, k
end

function M.of_class(net, list)
  local pos = {}
  for k, m in ipairs(list) do pos[k] = { M.position(net, m) } end
  local _, _, _, k = subtree(pos, 0, 64)
  return k
end

function M.total(net, orders)
  local sum = 0
  for c = 0, 9 do sum = sum + M.of_class(net, orders[c]) end
  return sum
end

return M
