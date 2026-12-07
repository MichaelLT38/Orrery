-- The measured facts of the four designs, gathered from files that tools wrote. tools/results.lua
-- prints them as the results table, and tools/manual_facts.lua writes them as numbers and tables
-- for the manual. Nothing in here is typed by hand.
--
--   local F = dofile('tools/facts.lua')
--   local data = F.gather{ root = 'build', board = FILE, power = FILE, seeds = DIR }
--
-- Sources:
--   model/<name>/manifest.txt and the model files   network shape, accuracy, bytes stored
--   <root>/<design>/impl_1/*.mrp, *.areasrr, *.twr   cells, memories, cells per module, Fmax
--   seeds DIR                                        Fmax of every placement seed (tools/seeds.lua)
--   board FILE                                       clocks per image and link throughput, measured on
--                                                    the board (luajit host/cli.lua board-test --record FILE)
--   power FILE                                       power estimates (tools/power.tcl), if present
--
-- data.designs is a list, one entry per design:
--   name, build, network        the design, its build folder, its network in words
--   x                           acc, weights, weight_bits, params, param_bits, stored (bytes)
--   mrp, area, twr, path        the parsed reports (tools/radiant.lua); nil if there is no build
--   eng, plat                   synthesis cells of the engine modules and of the platform modules
--   sweep                       f (sorted Fmax of the routed seeds), ran, rows, mean, std; nil without seeds
--   runs                        the board runs by variant: single, dual, stream, acc16
--   cpi                         clocks per image of the first of single, dual, stream that was run
--   power                       this design's entry of the power file
-- data.board and data.power are the two files as tables.
--
-- "Engine" cells are the modules that compute: the engines, the processing elements, the
-- requantizer, ARGMAX and the LUT network. "Platform" cells are the link, the registers, the
-- memories' glue, the sequencer, the boot loader and the status light.
local R = dofile((debug.getinfo(1, 'S').source:sub(2):gsub('[^/\\]+$', '')) .. 'radiant.lua')
local F = { R = R }

F.CLK = 24e6           -- the oscillator's nominal frequency

function F.manifest(dir)
  local m = {}
  local f = io.open(dir .. '/manifest.txt', 'r')
  if not f then return nil end
  for l in f:lines() do
    local k, v = l:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
    if k then m[k] = tonumber(v) or v end
  end
  f:close()
  return m
end
local function size_of(path)
  local f = io.open(path, 'rb'); if not f then return 0 end
  local n = f:seek('end'); f:close(); return n
end
local function loadtable(path)
  local chunk = path and loadfile(path)
  return chunk and chunk() or nil
end
-- 1234567 as "1,234,567"
function F.commas(n)
  local s = string.format('%d', n)
  local k
  repeat s, k = s:gsub('^(%d+)(%d%d%d)', '%1,%2') until k == 0
  return s
end

-- ---------------- the four designs ----------------
F.designs = {
  { name = 'npu', build = 'npu', model = 'model/mlp', network = 'MLP 784-64-10, INT8',
    describe = function(m)
      local w = m.l1_n_in * m.l1_n_out + m.l2_n_in * m.l2_n_out
      return { acc = m.int8_test_acc, weights = w, weight_bits = 8, params = m.l1_n_out + m.l2_n_out, param_bits = 32,
               stored = size_of('model/mlp/weights.bin') + size_of('model/mlp/params.bin') + size_of('model/mlp/program.bin') }
    end },
  { name = 'npu_cnn', build = 'npu_cnn', model = 'model/cnn', network = 'CNN: 3x3 conv, 8 channels, pool, FC 1352-10, INT8',
    describe = function(m)
      local w = m.conv_channels * 9 + m.pooled * 10
      return { acc = m.int8_test_acc, weights = w, weight_bits = 8, params = m.conv_channels + 10, param_bits = 32,
               stored = size_of('model/cnn/weights.bin') + size_of('model/cnn/params.bin') + size_of('model/cnn/program.bin') }
    end },
  { name = 'npu_bnn', build = 'npu_bnn', model = 'model/bnn', network = 'binarized MLP 784-256-10',
    describe = function(m)
      local w = m.n_in * m.n_hidden + m.n_hidden * m.n_out
      return { acc = m.int_test_acc, weights = w, weight_bits = 1, params = m.n_hidden + m.n_out, param_bits = 16,
               stored = size_of('model/bnn/weights.bin') + size_of('model/bnn/thresholds.bin') + size_of('model/bnn/program.bin') }
    end },
  { name = 'lutnet', build = 'lutnet_hw', model = 'model/lutnet_local', network = 'LUT network 576-1024-500-10',
    describe = function(m)
      return { acc = m.test_acc, weights = m.n1 + m.n2, weight_bits = 16, params = 0, param_bits = 0, stored = 0,
               network = string.format('LUT network %d-%d-%d-10', m.in_rows * m.in_cols, m.n1, m.n2) }
    end },
}

local PLATFORM = { '^%(top level%)$', '^u_core$', 'u_link', 'u_regs', 'u_mem', 'u_seq', 'u_boot', 'u_led' }
function F.is_platform(name)
  for _, p in ipairs(PLATFORM) do if name:find(p) then return true end end
  return false
end

function F.gather(opt)
  local board, power = loadtable(opt.board), loadtable(opt.power)
  local list = {}
  for _, def in ipairs(F.designs) do
    local d = { name = def.name, build = def.build, model = def.model, network = def.network, runs = {} }
    d.manifest = F.manifest(def.model)
    if d.manifest then
      d.x = def.describe(d.manifest)
      d.network = d.x.network or d.network
    end
    local s = R.read(opt.root, d.build, 'mrp');     d.mrp  = s and R.parse_mrp(s)
    s = R.read(opt.root, d.build, 'areasrr');       d.area = s and R.parse_area(s)
    s = R.read(opt.root, d.build, 'twr');           d.twr  = s and R.parse_twr(s)
    d.path = s and R.parse_path(s)
    if d.area then
      d.eng, d.plat = 0, 0
      for _, row in ipairs(d.area.rows) do
        local c = row.lut + 2 * row.carry
        if F.is_platform(row.name) then d.plat = d.plat + c else d.eng = d.eng + c end
      end
    end
    if opt.seeds then
      local f, ran, rows = R.sweep(opt.seeds, d.build)
      local mean, std = R.stats(f)
      d.sweep = { f = f, ran = ran, rows = rows, mean = mean, std = std }
    end
    for _, r in ipairs(board and board.runs or {}) do
      if r.design == d.name then d.runs[r.variant] = r end
    end
    for _, v in ipairs{ 'single', 'dual', 'stream' } do
      local r = d.runs[v]
      if r and not d.cpi then d.cpi = r.clocks / r.images end
    end
    d.power = power and (power[d.build] or power[d.name]) or nil
    list[#list + 1] = d
  end
  return { designs = list, board = board, power = power }
end

return F
