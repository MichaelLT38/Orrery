-- Activity factor of a routed design, measured in its post-route simulation.
--
--   luajit tools/activity.lua NETLIST.vo DUMP.vcd
--
-- The power calculator wants one number per clock domain: the activity factor, which is how
-- often a registered output changes, as a percentage of the clock. A flip-flop that changes in
-- every clock has 100 %. This tool measures it:
--
--   activity factor = changes of flip-flop outputs / (flip-flops x clocks) x 100
--
-- The flip-flop outputs are the nets on the Q pins of the netlist's logic cells. Their changes
-- and the clocks are counted in the dump, which tools/sim_post.lua writes while one program
-- runs (tb/post/post_link.svh, power_run).
--
-- Radiant's power calculator can import a dump itself. With these netlists it filled in the
-- multipliers and left the logic at 0 %, so the number is measured here and handed over.
--
-- Prints one line:  af <percent> registers <n> clocks <n> changes <n>
local vo, vcd = arg[1], arg[2]
if not vo or not vcd then io.stderr:write('usage: luajit tools/activity.lua NETLIST.vo DUMP.vcd\n'); os.exit(2) end

-- flip-flop outputs: the nets on Q0 and Q1 of the logic cells
local is_q = {}
do
  local f = assert(io.open(vo, 'r'))
  local text = f:read('*a'); f:close()
  for net in text:gmatch('%.Q[01]%(%s*\\?([^%s%)]+)') do is_q[net] = true end
end

-- the dump: variables of the netlist's top level (the second scope), then their changes
local id_q, clk_id = {}, nil
local depth, in_defs = 0, true
local changes, clocks, n_q = 0, 0, 0
local skipping = false            -- inside $dumpvars ... $end or $dumpoff ... $end: values, not changes
for line in io.lines(vcd) do
  if in_defs then
    if line:find('^%$scope') then depth = depth + 1
    elseif line:find('^%$upscope') then depth = depth - 1
    elseif depth == 2 and line:find('^%$var') then
      local width, id, name = line:match('^%$var%s+%S+%s+(%d+)%s+(%S+)%s+(.-)%s+%$end')
      if width == '1' then
        if is_q[name] then id_q[id] = true; n_q = n_q + 1 end
        if name == 'u_top.clk' or name == 'clk' then clk_id = id end
      end
    elseif line:find('^%$enddefinitions') then in_defs = false
    end
  else
    local c = line:sub(1, 1)
    if c == '$' then
      if line:find('^%$dumpvars') or line:find('^%$dumpoff') or line:find('^%$dumpon') or line:find('^%$dumpall') then skipping = true
      elseif line:find('^%$end') then skipping = false end
    elseif not skipping and (c == '0' or c == '1') then
      local id = line:sub(2)
      if id_q[id] then changes = changes + 1 end
      if id == clk_id and c == '1' then clocks = clocks + 1 end
    end
  end
end
if not clk_id or clocks == 0 or n_q == 0 then
  io.stderr:write(string.format('activity: clock %s, %d clocks, %d flip-flop outputs found in the dump\n', tostring(clk_id), clocks, n_q))
  os.exit(1)
end
print(string.format('af %.3f registers %d clocks %d changes %d', 100 * changes / (n_q * clocks), n_q, clocks, changes))
