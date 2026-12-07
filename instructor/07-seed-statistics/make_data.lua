-- Writes labs/07-seed-statistics/sweeps.lua from the seed sweeps of this project, and
-- labs/07-seed-statistics/expected.lua from the solution.
--
--   luajit instructor/07-seed-statistics/make_data.lua        (from the repository root)
--
-- The sweeps are read from build/, which a clone of the repository does not have. The lab works
-- from the file that this script wrote.
local O = dofile('tools/orrery.lua')
local R = dofile('tools/radiant.lua')
local lab, sol = 'labs/07-seed-statistics', 'instructor/07-seed-statistics'

local SWEEPS = {
  { key = 'access_check_before', dir = 'build/seeds_p4b', what = 'before the rewrite of the link\'s access check' },
  { key = 'access_check_after',  dir = 'build/seeds_p5a', what = 'after it' },
  { key = 'operand_checks',      dir = 'build/seeds_p7',  what = 'after the engines gained more operand checks' },
}
local t = { '-- Seed sweeps of this project: Fmax in MHz of every routed seed, in the order of the seeds.',
            '-- Written by instructor/07-seed-statistics/make_data.lua from the place-and-route runs.', 'return {' }
for _, s in ipairs(SWEEPS) do
  t[#t + 1] = string.format('  %s = {      -- %s', s.key, s.what)
  for _, d in ipairs{ 'npu', 'npu_cnn', 'npu_bnn', 'lutnet_hw' } do
    local _, ran, rows = R.sweep(s.dir, d)
    local v = {}
    for _, row in ipairs(rows) do local x = row:match(': ([%d%.]+)$'); if x then v[#v + 1] = x end end
    if #v >= 4 then t[#t + 1] = string.format('    %s = { %s },', d == 'lutnet_hw' and 'lutnet' or d, table.concat(v, ', ')) end
  end
  t[#t + 1] = '  },'
end
t[#t + 1] = '}'
O.spit(lab .. '/sweeps.lua', table.concat(t, '\n') .. '\n')
print('written ' .. lab .. '/sweeps.lua')

-- expected values of the functions on fixed test lists
local S = dofile(sol .. '/stats.lua')
local tests = dofile(lab .. '/tests.lua')
local e = { '-- Expected results of lab 7, written by instructor/07-seed-statistics/make_data.lua. Do not edit.', 'return {' }
for k, case in ipairs(tests) do
  local tv, se = S.welch(case.a, case.b)
  e[#e + 1] = string.format('  { mean = %.9f, std = %.9f, t = %.9f, se = %.9f },', S.mean(case.a), S.std(case.a), tv, se)
end
e[#e + 1] = '}'
O.spit(lab .. '/expected.lua', table.concat(e, '\n') .. '\n')
print('written ' .. lab .. '/expected.lua')
