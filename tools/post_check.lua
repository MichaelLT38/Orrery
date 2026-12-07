-- Verdict on a post-route simulation: reads Questa's log and decides whether the run counts.
--
--   luajit tools/post_check.lua --log RUN.LOG --netlist DESIGN.vo [--async sck,mosi] [--settle 50]
--                               [--record FILE --design NAME]
--
-- With --record the counts and the verdict are also stored under NAME in FILE, a Lua table that
-- keeps the entries of the other designs (docs/measurements/postroute.lua, which the manual's
-- tables read).
--
-- A post-route simulation prints three kinds of message besides the testbench's own. This tool
-- sorts them, because two kinds are expected and must not hide the third.
--
--   1. Read/write conflicts of a block RAM: one clock read and wrote the same row, for which the
--      device defines no read data (rtl/mem/ram_dp.sv, rule 1). None is allowed. The judge is
--      the watcher that tb/post/post_checks.sv attaches to every block RAM. It samples at the
--      clock edge and reports an error with the RAM's name. Each watcher also prints one line at
--      the start, and this tool compares their number with the block RAMs in the netlist.
--      The vendor's model prints "Write-Read collision detected" as well. That message is only
--      counted here: the model prints it whenever both enables are high at one row, also between
--      two clock edges while a signal is still on its way.
--   2. Timing checks ($setup, $hold, ...) of a cell in the netlist. They are sorted into
--        a. the first --settle nanoseconds, which covers the first clock edge (at about 16 ns)
--           and ends before the second. The simulation starts with every net unknown, and the
--           oscillator model gives its first edge while constants are still travelling through
--           the routing delays. A real device has finished configuration long before its first
--           clock edge. Allowed, provided the simulation runs with +no_notifier: otherwise such
--           a check sets a flip-flop to X, and with the reset already asserted it stays X.
--        b. a flip-flop whose data input comes from one of the --async pins, directly or through
--           the one LUT of its own logic cell. The PC's SPI clock has no relation to the FPGA's
--           clock, so the first flip-flop of each synchroniser sees its input change inside its
--           setup or hold window now and then. That is what the second flip-flop is for.
--           Allowed, and the netlist is used to prove that the input does come from the pin.
--        c. everything else. Not allowed: a path is slower than the clock.
--   3. The testbench's verdict line (TB_<name> PASS) and its errors.
--
-- Exit status 0 if the run counts, 1 if not.

local opt = { async = 'sck,mosi', settle = 50 }
do
  local i = 1
  while arg[i] do
    local a = arg[i]
    if a == '--log' then i = i + 1; opt.log = arg[i]
    elseif a == '--netlist' then i = i + 1; opt.netlist = arg[i]
    elseif a == '--async' then i = i + 1; opt.async = arg[i]
    elseif a == '--settle' then i = i + 1; opt.settle = tonumber(arg[i])
    elseif a == '--record' then i = i + 1; opt.record = arg[i]
    elseif a == '--design' then i = i + 1; opt.design = arg[i]
    else io.stderr:write('unknown option ' .. a .. '\n'); os.exit(2) end
    i = i + 1
  end
  if not opt.log then io.stderr:write('usage: luajit tools/post_check.lua --log RUN.LOG --netlist DESIGN.vo\n'); os.exit(2) end
end

local UNIT = { fs = 1e-6, ps = 1e-3, ns = 1, us = 1e3, ms = 1e6, s = 1e9 }     -- to nanoseconds

-- ---------------- the log ----------------
local lines = {}
for l in io.lines(opt.log) do lines[#lines + 1] = l end

local collisions, verdict, tb_errors = 0, nil, {}
local watchers = 0
local early, async, other = 0, {}, {}        -- timing checks by class
local n_checks = 0

-- instance -> { [pin] = count } for the checks after the settling time
local late = {}
for i, l in ipairs(lines) do
  if l:find('Write-Read collision detected', 1, true) then
    collisions = collisions + 1
  elseif l:find('EBR_WATCH ', 1, true) then
    watchers = watchers + 1
  elseif l:find('TB_[%w_]+ PASS') or l:find('TB_[%w_]+ FAIL') then
    verdict = l:match('(TB_[%w_]+ %u+.*)')
  else
    local kind, args = l:match('%*%* Error: %$(%w+)%((.-)%);')
    if kind then
      n_checks = n_checks + 1
      -- the data pin is the argument without an edge in front of it
      local pin
      for a in args:gmatch('[^,]+') do
        a = a:gsub('^%s+', '')
        if not a:find('^posedge') and not a:find('^negedge') and a:find(':') then pin = a:match('^([%w_%[%]]+):') end
      end
      local nxt = lines[i + 1] or ''
      local t, unit = nxt:match('Time: (%d+) (%a+)')
      local inst = nxt:match('Process: (%S+)') or nxt:match('Instance: (%S+)') or '?'
      inst = inst:gsub('^/[^/]+/[^/]+/', ''):gsub('^\\', '')      -- drop /testbench/dut/ and the escape
      local ns = t and tonumber(t) * (UNIT[unit] or 1) or math.huge
      if ns < opt.settle then
        early = early + 1
      else
        late[inst] = late[inst] or {}
        late[inst][pin or '?'] = (late[inst][pin or '?'] or 0) + 1
      end
    elseif l:find('%*%* Error:') or l:find('%*%* Fatal:') then
      tb_errors[#tb_errors + 1] = l
    end
  end
end

-- ---------------- the netlist: which instance pins are fed from an asynchronous pin ----------------
-- backanno names the net of input port p "p_c" and the input side of a bidirectional port "p_in".
-- A feed-through LUT in between keeps the prefix "p_c.".
local pads = {}
for p in opt.async:gmatch('[^,%s]+') do pads[#pads + 1] = p end
local function pad_of(net)
  for _, p in ipairs(pads) do
    if net == p .. '_c' or net == p .. '_in' or net:sub(1, #p + 3) == p .. '_c.' then return p end
  end
  return nil
end
local function fed_from_pin(inst, pin)
  if not opt.netlist then return nil end
  local f = io.open(opt.netlist, 'r')
  if not f then return nil end
  local want = '\\' .. inst .. ' ('
  local stmt
  for l in f:lines() do
    if stmt then
      stmt[#stmt + 1] = l
      if l:find(');', 1, true) then break end
    elseif l:find(want, 1, true) then
      stmt = { l }
      if l:find(');', 1, true) then break end
    end
  end
  f:close()
  if not stmt then return nil end
  local text = table.concat(stmt, ' ')
  local function net_of(port) return text:match('%.' .. port .. '%(%s*\\?([^%s%)]+)') end
  local net = net_of(pin)
  if not net then return nil end
  if pad_of(net) then return pad_of(net) end
  -- one LUT in between: the cell's own LUT k drives DIk (its output Fk is the same net), and
  -- one of that LUT's inputs Ak, Bk, Ck, Dk is the pin
  local k = pin:match('^DI(%d)$')
  if k and net_of('F' .. k) == net then
    for _, input in ipairs{ 'A', 'B', 'C', 'D' } do
      local n = net_of(input .. k)
      if n and pad_of(n) then return pad_of(n) end
    end
  end
  return nil
end

local n_async, n_other = 0, 0
local names = {}
for inst in pairs(late) do names[#names + 1] = inst end
table.sort(names)
for _, inst in ipairs(names) do
  for pin, n in pairs(late[inst]) do
    local pad = (pin ~= '?') and fed_from_pin(inst, pin)
    if pad then
      n_async = n_async + n
      async[#async + 1] = string.format('%s.%s, fed from pin %s: %d', inst, pin, pad, n)
    else
      n_other = n_other + n
      other[#other + 1] = string.format('%s.%s: %d', inst, pin, n)
    end
  end
end

-- Block RAMs in the netlist: backanno wraps the library cell in modules named EBR_B<suffix>, and
-- each RAM is one instance of such a module. (The instance name may be on the next line.)
local n_ebr
if opt.netlist then
  local f = io.open(opt.netlist, 'r')
  if f then
    local text = f:read('*a'); f:close()
    n_ebr = 0
    for _ in text:gmatch('\n%s*EBR_B[%w_]+%s+\\') do n_ebr = n_ebr + 1 end
  end
end
local watched = watchers > 0 and (n_ebr == nil or n_ebr == watchers)

-- ---------------- report ----------------
local pass = verdict and verdict:find(' PASS') and #tb_errors == 0 and watched and n_other == 0
print(('post-route simulation  %s'):format(opt.log))
print(('  testbench            %s'):format(verdict or 'no verdict line (the simulation did not finish)'))
for k = 1, math.min(#tb_errors, 8) do print('    ' .. tb_errors[k]:sub(1, 200)) end
if #tb_errors > 8 then print(('    ... and %d more'):format(#tb_errors - 8)) end
print(('  block RAMs           %s in the netlist, %d watched%s'):format(n_ebr and tostring(n_ebr) or '?', watchers,
  watched and '; a conflict at a clock edge would be listed above as an error' or '   (NOT ALL WATCHED)'))
print(('  vendor model         %d "Write-Read collision" messages (counted only, see the header of this tool)'):format(collisions))
print(('  timing checks        %d reported'):format(n_checks))
print(('    %6d  in the first %d ns, while the netlist settles from its unknown start'):format(early, opt.settle))
print(('    %6d  on flip-flops that sample an asynchronous pin (%s)'):format(n_async, opt.async))
for _, s in ipairs(async) do print('              ' .. s) end
print(('    %6d  elsewhere'):format(n_other))
for k = 1, math.min(#other, 20) do print('              ' .. other[k]) end
if #other > 20 then print(('              ... and %d more cells'):format(#other - 20)) end
print(('  verdict              %s'):format(pass and 'PASS' or 'FAIL'))

if opt.record and opt.design then
  local chunk = loadfile(opt.record)
  local all = chunk and chunk() or {}
  all[opt.design] = { date = os.date('%Y-%m-%d'), pass = pass and true or false, block_rams = n_ebr or 0, watched = watchers,
                      collisions = collisions, checks = n_checks, early = early, async = n_async, other = n_other, settle_ns = opt.settle }
  local names = {}
  for name in pairs(all) do names[#names + 1] = name end
  table.sort(names)
  local t = { '-- Post-route simulations, written by tools/post_check.lua (through tools/sim_post.lua). Do not edit by hand.',
              '-- block_rams: in the netlist; watched: with a row-conflict watcher attached. collisions: messages of the',
              '-- vendor\'s RAM model, which are counted and not judged. checks: timing checks that fired, of which `early`',
              '-- in the first settle_ns nanoseconds, `async` on flip-flops fed from an asynchronous pin, `other` elsewhere.',
              'return {' }
  for _, name in ipairs(names) do
    local e = all[name]
    t[#t + 1] = string.format('  %s = { date = %q, pass = %s, block_rams = %d, watched = %d, collisions = %d, checks = %d, early = %d, async = %d, other = %d, settle_ns = %d },',
      name, e.date, tostring(e.pass), e.block_rams, e.watched, e.collisions, e.checks, e.early, e.async, e.other, e.settle_ns)
  end
  t[#t + 1] = '}'
  local f = assert(io.open(opt.record, 'w'), 'cannot write ' .. opt.record)
  f:write(table.concat(t, '\n'), '\n'); f:close()
  print('  recorded in          ' .. opt.record)
end
os.exit(pass and 0 or 1)
