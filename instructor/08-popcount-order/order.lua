-- Lab 8, a solution: order the neurons of a class so that every subtree of the adder tree covers
-- a compact part of the image.
--
-- The tree has 64 leaves. Its left half takes the first 32 neurons and its right half the rest,
-- and so on down. The neurons are divided the same way: split them in two groups of the sizes
-- that the two halves of the tree hold, along the direction in which they are spread furthest,
-- and order each group in the same manner.
local cost = dofile('cost.lua')

local function arrange(net, set, capacity)
  if #set <= 1 then return set end
  local half = capacity / 2
  if #set <= half then return arrange(net, set, half) end
  -- the spread of the set in rows and in columns
  local rmin, rmax, cmin, cmax = math.huge, -math.huge, math.huge, -math.huge
  local pos = {}
  for _, m in ipairs(set) do
    local r, c = cost.position(net, m)
    pos[m] = { r, c }
    rmin, rmax, cmin, cmax = math.min(rmin, r), math.max(rmax, r), math.min(cmin, c), math.max(cmax, c)
  end
  local axis = (rmax - rmin >= cmax - cmin) and 1 or 2
  table.sort(set, function(a, b)
    if pos[a][axis] ~= pos[b][axis] then return pos[a][axis] < pos[b][axis] end
    return a < b
  end)
  local left, right = {}, {}
  for k, m in ipairs(set) do
    if k <= half then left[#left + 1] = m else right[#right + 1] = m end
  end
  left, right = arrange(net, left, half), arrange(net, right, half)
  local out = {}
  for _, m in ipairs(left) do out[#out + 1] = m end
  for _, m in ipairs(right) do out[#out + 1] = m end
  return out
end

return function(net, class, neurons)
  local set = {}
  for k, m in ipairs(neurons) do set[k] = m end
  return arrange(net, set, 64)
end
