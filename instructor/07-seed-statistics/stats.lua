-- Lab 7, a solution.
local M = {}

function M.mean(list)
  local sum = 0
  for _, x in ipairs(list) do sum = sum + x end
  return sum / #list
end

function M.std(list)
  local m, ss = M.mean(list), 0
  for _, x in ipairs(list) do ss = ss + (x - m) ^ 2 end
  return math.sqrt(ss / (#list - 1))
end

function M.welch(a, b)
  local se = math.sqrt(M.std(a) ^ 2 / #a + M.std(b) ^ 2 / #b)
  return (M.mean(b) - M.mean(a)) / se, se
end

-- n > 2 (2.1 s / delta)^2
function M.seeds_needed(s, delta)
  return math.floor(2 * (2.1 * s / delta) ^ 2) + 1
end

return M
