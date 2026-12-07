-- The check of lab 7. tools/lab.lua runs it in a copy of this folder.
return {
  title = 'Reading a seed sweep',
  check = function(ctx)
    local M = ctx.load('stats.lua')
    local tests, expected = ctx.load('tests.lua'), ctx.load('expected.lua')
    local function close(x, y) return type(x) == 'number' and math.abs(x - y) <= 1e-7 * math.max(1, math.abs(y)) end
    for k, case in ipairs(tests) do
      local e = expected[k]
      local mean, std = M.mean(case.a), M.std(case.a)
      if not close(mean, e.mean) then return false, string.format('M.mean, test list %d: got %s, expected %.6f', k, tostring(mean), e.mean) end
      if not close(std, e.std) then return false, string.format('M.std, test list %d: got %s, expected %.6f', k, tostring(std), e.std) end
      local t, se = M.welch(case.a, case.b)
      if not close(t, e.t) or not close(se, e.se) then
        return false, string.format('M.welch, test lists %d: got t = %s and se = %s, expected %.6f and %.6f', k, tostring(t), tostring(se), e.t, e.se)
      end
    end
    for _, c in ipairs{ { 1.2, 0.5, 51 }, { 1.0, 2.1, 3 }, { 1.5, 0.8, 32 }, { 0.5, 1.0, 3 } } do
      local n = M.seeds_needed(c[1], c[2])
      if n ~= c[3] then return false, string.format('M.seeds_needed(%g, %g): got %s, expected %d', c[1], c[2], tostring(n), c[3]) end
    end
    local ok, message = ctx.check_answers()
    if not ok then return false, message end
    return true, #tests .. ' test lists, ' .. message
  end,
}
