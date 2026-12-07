-- Placement-seed sweep with one place-and-route process per seed, several at a time.
--
--   luajit tools/seeds.lua --out build/seeds_x                          all four designs, seeds 1 to 8
--   luajit tools/seeds.lua --out build/seeds_x --designs lutnet_hw      one design (comma-separated list)
--   luajit tools/seeds.lua --out build/seeds_x --against build/seeds    and compare with an earlier sweep
--   options: --seeds 1,2,3,4   --parallel 8
--
-- It starts tools/seed_sweep.tcl once per seed. Each run places and routes the mapped designs in
-- build/<design>/impl_1 with that seed and writes seed_<k>.par and seed_<k>.twr to <out>/<design>.
-- A seed that already has its .twr is skipped, so an interrupted sweep can be started again.
-- The designs must not be rebuilt while a sweep runs: it reads their mapped netlists.
--
-- One seed of an NPU design takes about two minutes. A seed of a LUT network takes eight minutes
-- if it routes and more than an hour if it does not, which is why the seeds run side by side.
-- Place and route uses one core per run.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local opts = O.args(arg, { out = true, designs = true, seeds = true, parallel = true, against = true })
local out = (opts.out or 'build/seeds'):gsub('\\', '/')
local designs, seeds = {}, {}
for d in (opts.designs or 'npu,npu_bnn,npu_cnn,lutnet_hw'):gmatch('[^,%s]+') do designs[#designs + 1] = d end
for k in (opts.seeds or '1,2,3,4,5,6,7,8'):gmatch('%d+') do seeds[#seeds + 1] = tonumber(k) end
local parallel = tonumber(opts.parallel) or 8
O.mkdir(O.root .. '/' .. out)

-- the started processes inherit these
O.setenv('ORRERY_SWEEP_DESIGNS', table.concat(designs, ' '))
O.setenv('ORRERY_SWEEP_OUT', out)
local function log_of(k) return O.root .. '/' .. out .. '/seed_' .. k .. '_' .. table.concat(designs, '+') .. '.log' end
-- radiantc ends its output with this line, whatever happened before
local function finished(k) return (O.slurp(log_of(k)) or ''):find('Thank you for using Radiant', 1, true) ~= nil end

local t0, started, next_seed = O.clock(), {}, 1
while true do
  local running = 0
  for _, k in ipairs(started) do if not finished(k) then running = running + 1 end end
  while running < parallel and seeds[next_seed] do
    local k = seeds[next_seed]
    next_seed = next_seed + 1
    os.remove(log_of(k))
    O.setenv('ORRERY_SWEEP_SEEDS', tostring(k))
    O.run('cd /d "' .. O.win(O.root) .. '" && start "" /b "' .. O.radiantc() .. '" "' .. O.win(O.root .. '/tools/seed_sweep.tcl') .. '" > "' .. O.win(log_of(k)) .. '" 2>&1')
    started[#started + 1] = k
    running = running + 1
    O.sleep(300)
  end
  if running == 0 and not seeds[next_seed] then break end
  O.sleep(5000)
end
print(string.format('%d seeds of %s in %.0f min', #seeds, table.concat(designs, ', '), (O.clock() - t0) / 60)); io.stdout:flush()

local cmd = '"' .. O.luajit .. '" "' .. O.win(O.root .. '/tools/report.lua') .. '" --seeds ' .. out
for a in (opts.against or ''):gmatch('[^,%s]+') do cmd = cmd .. ' --against ' .. a end
O.run('cd /d "' .. O.win(O.root) .. '" && ' .. cmd .. ' ' .. table.concat(designs, ' '))
