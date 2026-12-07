-- Lab 1, a solution.
local M = {}

-- the width of a two's-complement register that holds every value from lo to hi
local function width(lo, hi)
  local n = 1
  while -(2 ^ (n - 1)) > lo or 2 ^ (n - 1) - 1 < hi do n = n + 1 end
  return n
end

function M.proven(layer, X)
  local B = 0
  for o = 0, layer.n_out - 1 do
    local sum_abs = 0
    for i = 0, layer.n_in - 1 do sum_abs = sum_abs + math.abs(layer.w(o, i)) end
    B = math.max(B, math.abs(layer.start(o)) + X * sum_abs)
  end
  return B, width(-B, B)
end

function M.final_range(layer, X)
  local lo, hi = math.huge, -math.huge
  for o = 0, layer.n_out - 1 do
    local neg, pos = 0, 0
    for i = 0, layer.n_in - 1 do
      local w = layer.w(o, i)
      if w < 0 then neg = neg + w else pos = pos + w end
    end
    lo = math.min(lo, layer.start(o) + X * neg)
    hi = math.max(hi, layer.start(o) + X * pos)
  end
  return lo, hi, width(lo, hi)
end

return M
