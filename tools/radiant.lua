-- Parsers for the reports that Radiant writes for a build. Used by tools/report.lua (the
-- measurement reports) and tools/results.lua (the results table).
--
--   local R = dofile('tools/radiant.lua')
--   R.read(root, design, ext)   text of <root>/<design>/impl_1/<design>_impl_1.<ext>, or nil
--   R.parse_mrp(text)           map report: cells, DSP and RAM counts, dropped constraints
--   R.parse_srr(text)           synthesis log: RAMs that Synplify inferred (warning FX107)
--   R.parse_twr(text)           timing report: constraint, Fmax, worst setup path
--   R.parse_path(text)          timing report: the delays along the worst setup path, by kind
--   R.parse_par(text)           place and route: unrouted connections, one line per placement seed
--   R.parse_area(text)          hierarchical area report: registers, LUTs, carry cells per module
--   R.sweep(dir, design)        one seed sweep: sorted Fmax of the routed seeds, seeds run, text per seed
--   R.stats(list)               mean and sample standard deviation
local R = {}

function R.read(root, design, ext)
  for _, p in ipairs{ string.format('%s/%s/impl_1/%s_impl_1.%s', root, design, design, ext),
                      string.format('%s/%s/%s_impl_1.%s', root, design, design, ext) } do
    local f = io.open(p, 'r')
    if f then local s = f:read('*a'); f:close(); return s end
  end
  return nil
end

local function num(s) return s and tonumber((s:gsub(',', ''))) end

-- ---------------- map report ----------------
local function parse_mrp(s)
  local r = {}
  r.lut, r.lut_of      = s:match('Number of LUT4s:%s+(%d+) out of%s+(%d+)')
  r.reg                = s:match('Number of slice registers:%s+(%d+)')
  r.logic              = s:match('Number of logic LUT4s:%s+(%d+)')
  r.feedthru           = s:match('Number of inserted feedthru LUT4s:%s+(%d+)')
  r.replicated         = s:match('Number of replicated LUT4s:%s+(%d+)')
  r.ripple_lut         = s:match('Number of ripple logic:%s+%d+ %((%d+) LUT4s%)')
  r.dsp                = s:match('Number of DSPs:%s+(%d+)')
  r.ebr                = s:match('Number of EBRs:%s+(%d+)')
  r.spram              = s:match('Number of SRAMs:%s+(%d+)')
  r.dropped            = s:match('Total number of constraints dropped:%s+(%d+)')
  for k, v in pairs(r) do r[k] = num(v) end
  return r
end

-- ---------------- synthesis log ----------------
local function parse_srr(s)
  local r = { rw = {} }
  local seen = {}
  for name in s:gmatch('@W: FX107 [^\n]-|RAM (%S+)') do
    name = name:gsub('\\', '')
    if not seen[name] then seen[name] = true; r.rw[#r.rw + 1] = name end
  end
  return r
end

-- ---------------- timing report ----------------
local function parse_twr(s)
  local r = {}
  r.constraint = s:match('(create_clock[^\n]-)%s*\n')
  r.period     = num(s:match('create_clock[^\n]-%-period%s+([%d%.]+)'))
  r.actual_ns, r.fmax = s:match('Actual %(all paths%)%s*|%s*([%d%.]+) ns%s*|%s*([%d%.]+) MHz')
  r.actual_ns, r.fmax = num(r.actual_ns), num(r.fmax)
  -- every clock of the setup check: the Fomu designs have two (48 MHz for USB, 24 MHz)
  r.clocks = {}
  local summary = s:match('\n2%.1  Clock Summary\n(.-)\n2%.2  Endpoint slacks') or ''
  for name, target, fmax in summary:gmatch('Clock "([^"]+)".-Target |%s*[%d%.]+ ns |%s*([%d%.]+) MHz.-Actual %(all paths%)%s*|%s*[%d%.]+ ns%s*|%s*([%d%.]+) MHz') do
    r.clocks[#r.clocks + 1] = { name = name, target = num(target), fmax = num(fmax) }
  end
  r.setup_errors = num(s:match('Setup at Speed Grade[^\n]-Timing Errors:%s*(%d+) endpoints'))
  r.hold_errors  = num(s:match('Hold at Speed Grade[^\n]-Timing Errors:%s*(%d+) endpoints'))
  -- the first detailed path in the report is the worst setup path
  local p = s:match('Path Begin%s*:.-Path Slack[^\n]*')
  if p then
    r.path_begin  = p:match('Path Begin%s*:%s*(%S+)')
    r.path_end    = p:match('Path End%s*:%s*{?%s*(%S+)')
    r.levels      = num(p:match('Logic Level%s*:%s*(%d+)'))
    r.route_pct   = num(p:match('Delay Ratio%s*:%s*([%d%.]+)%% %(route%)'))
    r.path_slack  = num(p:match('Path Slack%s*:%s*(%-?[%d%.]+) ns'))
  end
  return r
end

-- The first detailed path of a timing report, which is the slowest setup path: what its delay
-- consists of. Every line of the "Data Path" table is one step, a cell or a net.
--   clk_to_q            delay from the clock edge to the output of the first register
--   lut, n_lut          lookup tables on the path (input to F or Z output)
--   carry, n_carry      steps along a carry chain (input or carry-in to carry-out)
--   net, n_net, max_net wires between cells: their sum, their number, the longest
--   setup               setup time of the last register
--   total               clk_to_q + lut + carry + net + setup: the shortest clock period for this path
local function parse_path(s)
  local a = s:find('\nData Path', 1, true)
  if not a then return nil end
  local b = s:find('Destination Clock Path', a, true) or #s
  local c = s:find('Path Slack', b, true) or #s
  local r = { clk_to_q = 0, lut = 0, n_lut = 0, carry = 0, n_carry = 0, net = 0, n_net = 0, max_net = 0, other = 0 }
  for line in s:sub(a, b - 1):gmatch('[^\n]+') do
    local net = line:match('NET DELAY%s+([%d%.]+)%s+[%d%.]+')
    local name, incr = line:match('([%u%d_]+_DELAY)%s+([%d%.]+)%s+[%d%.]+')
    if net then
      net = tonumber(net)
      if net > 0 then r.net, r.n_net, r.max_net = r.net + net, r.n_net + 1, math.max(r.max_net, net) end
    elseif name then
      incr = tonumber(incr)
      if name:find('^CLK_TO_Q') then r.clk_to_q = r.clk_to_q + incr
      elseif name:find('COUT') then r.carry, r.n_carry = r.carry + incr, r.n_carry + 1
      elseif name:find('_TO_F') or name:find('_TO_Z') then r.lut, r.n_lut = r.lut + incr, r.n_lut + 1
      else r.other = r.other + incr end
    end
  end
  r.setup = num(s:sub(b, c):match('Setup time%s+%-%(([%d%.]+)%)')) or 0
  r.total = r.clk_to_q + r.lut + r.carry + r.net + r.other + r.setup
  return r
end

-- ---------------- place and route ----------------
local function parse_par(s)
  local r = { seeds = {} }
  -- a failed run reports "<n/a>" in its summary; the router's last line still has the count
  r.unrouted = num(s:match('PAR_SUMMARY::Number of unrouted conns = (%d+)')) or
               num(s:match('End of route%.[^\n]-;%s*(%d+) unrouted'))
  for line in s:gmatch('[^\n]+') do
    local id, best, rest = line:match('^(%d+_%d+)%s+(%*?)%s*(.*)$')
    if id then
      local f = {}
      for w in rest:gmatch('%S+') do f[#f + 1] = w end
      r.seeds[#r.seeds + 1] = { id = id, best = best == '*', unrouted = f[1], slack = f[2], time = f[#f - 1], status = f[#f] }
    end
  end
  return r
end

-- ---------------- hierarchical area ----------------
-- Each block lists totals for an instance INCLUDING its children. "Self" counts are found by
-- subtracting the direct children. Instances from generate loops (g_pe[3]...) are merged.
local function parse_area(s)
  local inst, order = {}, {}
  local blocks = {}
  local pos = 1
  while true do
    local a, b = s:find('########%s+Utilization report for', pos, false)
    if not a then break end
    local nxt = s:find('########%s+Utilization report for', b + 1, false)
    blocks[#blocks + 1] = s:sub(a, (nxt or #s + 1) - 1)
    pos = b + 1
  end
  for _, blk in ipairs(blocks) do
    local top    = blk:match('Top level view:%s+(%S+)')
    local path   = blk:match('Instance path:%s+(%S+)')
    local parent = blk:match('Parent Instance:%s+(%S+)')
    local e = { path = path or top, parent = parent, top = top ~= nil,
                ff = num(blk:match('Total FLOPS%s+(%d+)')) or 0,
                lut = num(blk:match('Total LUTS%s+(%d+)')) or 0,
                carry = num(blk:match('Total CARRY CHAINS%s+(%d+)')) or 0 }
    if e.path then inst[e.path] = e; order[#order + 1] = e end
  end
  local top_entry
  for _, e in ipairs(order) do
    e.sff, e.slut, e.scarry = e.ff, e.lut, e.carry
    if e.top then top_entry = e end
  end
  for _, e in ipairs(order) do
    -- an instance directly under the top level has no "Parent Instance" line
    local p = (e.parent and inst[e.parent]) or (not e.top and top_entry) or nil
    if p then p.sff, p.slut, p.scarry = p.sff - e.ff, p.slut - e.lut, p.scarry - e.carry end
  end
  -- merge generate-loop copies and strip the common "u_top." prefix
  local merged, keys = {}, {}
  for _, e in ipairs(order) do
    local k = e.top and '(top level)' or e.path:gsub('%[%d+%]', '[*]'):gsub('^u_top%.', '')
    local m = merged[k]
    if not m then m = { name = k, n = 0, ff = 0, lut = 0, carry = 0 }; merged[k] = m; keys[#keys + 1] = m end
    m.n, m.ff, m.lut, m.carry = m.n + 1, m.ff + e.sff, m.lut + e.slut, m.carry + e.scarry
  end
  local total
  for _, e in ipairs(order) do if e.top then total = e end end
  table.sort(keys, function(x, y) return (x.lut + 2 * x.carry) > (y.lut + 2 * y.carry) end)
  return { rows = keys, total = total }
end

-- ---------------- seed sweeps (tools/seed_sweep.tcl) ----------------
local function slurp(p) local f = io.open(p, 'r'); if not f then return nil end; local s = f:read('*a'); f:close(); return s end

-- one sweep of one design: sorted Fmax of the routed seeds, seeds run, one text item per seed
function R.sweep(dir, d)
  local f, ran, rows = {}, 0, {}
  for k = 1, 64 do
    local par = slurp(string.format('%s/%s/seed_%d.par', dir, d, k))
    if par then
      ran = ran + 1
      local p = parse_par(par)
      local twr = slurp(string.format('%s/%s/seed_%d.twr', dir, d, k))
      local t = twr and parse_twr(twr) or {}
      local ok = p.unrouted == 0 and t.fmax ~= nil
      if ok then f[#f + 1] = t.fmax end
      -- a run that is still going, or was stopped, has a report without the final count
      rows[#rows + 1] = string.format('%d: %s', k, ok and string.format('%.2f', t.fmax)
        or (p.unrouted and ('not routed (' .. p.unrouted .. ' left)') or 'not finished'))
    end
  end
  table.sort(f)
  return f, ran, rows
end

-- mean and sample standard deviation
function R.stats(f)
  local n, sum, ss = #f, 0, 0
  if n == 0 then return nil end
  for _, v in ipairs(f) do sum = sum + v end
  local mean = sum / n
  for _, v in ipairs(f) do ss = ss + (v - mean) ^ 2 end
  return mean, n > 1 and math.sqrt(ss / (n - 1)) or 0
end

R.num, R.parse_mrp, R.parse_srr, R.parse_twr, R.parse_par, R.parse_area = num, parse_mrp, parse_srr, parse_twr, parse_par, parse_area
R.parse_path = parse_path
return R
