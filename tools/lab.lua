-- Checks a lab: runs the lab's own test on the files in its folder and prints PASS or FAIL.
--
--   luajit tools/lab.lua                    list the labs
--   luajit tools/lab.lua 3                  check lab 3 as it is in labs/03-.../
--   luajit tools/lab.lua 3 --solution       check the instructor's solution for lab 3
--   luajit tools/lab.lua all --solution     every lab: the solution must pass and the starter must fail
--   luajit tools/lab.lua 3 --seal           instructor: write the fingerprints of the answers of lab 3
--   luajit tools/lab.lua 9 --plus +SHOW=3   hand an argument to the lab's testbench (the handout says which exist)
--
-- A lab is a folder labs/NN-name/ with
--   README.md    the handout
--   lab.lua      the check: returns { title = ..., check = function(ctx) ... return ok, message end }
--   the starter files that the student edits, and what else the lab provides
-- The instructor's package is the folder instructor/NN-name/ with the files of a solution. With
-- --solution those files are laid over a copy of the lab folder before the check runs. The
-- student package is the repository without instructor/.
--
-- The check runs in a copy of the lab folder, build/lab_NN, so that it leaves nothing behind in
-- the lab folder. ctx offers:
--   ctx.dir                       the working copy, as a path with forward slashes
--   ctx.root                      the repository
--   ctx.plus                      the argument given with --plus, if any
--   ctx.load(file)                runs a Lua file of the working copy and returns its value
--   ctx.simulate{ top, files, lattice, plusargs }
--                                 compiles and runs a testbench with Questa. `files` are relative to
--                                 the repository, or to the working copy if they start with "./".
--                                 Returns the output. A testbench of a lab prints "LAB PASS" or
--                                 "LAB FAIL <reason>". The runner names the log of the last
--                                 simulation when a check fails.
--   ctx.verdict(output)           ok, message from such an output (an error of the simulator fails it)
--   ctx.build{ top, files, pdc }  builds a design with Radiant (synthesis, map, place and route), in
--                                 build/lab_NN_build. Returns a table with what the reports say:
--                                 fmax, levels, path_begin, path_end, path (the parts of the slowest
--                                 path, see tools/radiant.lua), lut, reg, and the names of the
--                                 timing report and the log. Returns nil and a message if the
--                                 build produced no timing report.
--   ctx.check_answers()           compares the numbers in answers.lua with their fingerprints in
--                                 answers.sealed.lua; returns ok, message
--
-- Answers. Where a lab asks for numbers, the student writes them into answers.lua. The lab folder
-- holds a fingerprint of each expected number (answers.sealed.lua), so the check can compare
-- without the folder giving the numbers away. `--seal` writes that file from the instructor's
-- answers.lua.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local opts, words = O.args(arg, { plus = true })

local function labs()
  local t = {}
  for _, name in ipairs(O.list(O.root .. '/labs', '^%d%d%-')) do
    if O.exists(O.root .. '/labs/' .. name .. '/lab.lua') then t[#t + 1] = name end
  end
  table.sort(t)
  return t
end
local function find(which)
  for _, name in ipairs(labs()) do
    if tonumber(name:sub(1, 2)) == tonumber(which) or name == which then return name end
  end
  error('there is no lab ' .. tostring(which) .. ' (luajit tools/lab.lua lists them)', 0)
end

-- Copies a folder tree with xcopy. /e all subfolders, /i the target is a folder, /y overwrite, /q quiet.
local function copy_tree(from, to)
  os.execute('xcopy "' .. O.win(from) .. '" "' .. O.win(to) .. '" /e /i /y /q >nul')
end

local function fingerprint(name, key, value) return O.sha256('lab ' .. name:sub(1, 2) .. ' ' .. key .. ' ' .. tostring(value)) end

local function seal(name)
  local chunk = assert(loadfile(O.root .. '/instructor/' .. name .. '/answers.lua'), 'instructor/' .. name .. '/answers.lua is missing')
  local answers, keys = chunk(), {}
  for k in pairs(answers) do keys[#keys + 1] = k end
  table.sort(keys)
  local t = { '-- Fingerprints of the expected answers, written by: luajit tools/lab.lua ' .. tonumber(name:sub(1, 2)) .. ' --seal', 'return {' }
  for _, k in ipairs(keys) do t[#t + 1] = string.format('  %s = %q,', k, fingerprint(name, k, answers[k])) end
  t[#t + 1] = '}'
  O.spit(O.root .. '/labs/' .. name .. '/answers.sealed.lua', table.concat(t, '\n') .. '\n')
  print('written labs/' .. name .. '/answers.sealed.lua (' .. #keys .. ' answers)')
end

local function run(name, solution)
  local src = O.root .. '/labs/' .. name
  local work = O.root .. '/build/lab_' .. name:sub(1, 2)
  O.mkdir(O.root .. '/build'); O.rmdir(work); copy_tree(src, work)
  if solution then
    local sol = O.root .. '/instructor/' .. name
    if not O.is_dir(sol) then return false, 'no solution in instructor/' .. name end
    copy_tree(sol, work)
  end
  local def = dofile(work .. '/lab.lua')
  local ctx = { dir = work, root = O.root, O = O, plus = opts.plus }
  local log
  function ctx.load(file)
    local chunk, err = loadfile(work .. '/' .. file)
    if not chunk then error(file .. ' does not load: ' .. tostring(err), 0) end
    return chunk()
  end
  function ctx.simulate(t)
    local files = {}
    for i, f in ipairs(t.files) do
      -- O.simulate takes paths relative to the repository
      files[i] = f:sub(1, 2) == './' and ('build/lab_' .. name:sub(1, 2) .. f:sub(2)) or f
    end
    -- the argument from the command line goes first: where a name occurs twice, the simulator
    -- takes the first
    local plus = {}
    if opts.plus then plus[#plus + 1] = opts.plus end
    for _, p in ipairs(t.plusargs or {}) do plus[#plus + 1] = p end
    local run_name = 'lab_' .. name:sub(1, 2) .. '_' .. t.top
    log = 'build/sim_' .. run_name .. '/sim.log'
    return (O.simulate{ top = t.top, name = run_name, files = files, lattice = t.lattice, plusargs = plus })
  end
  function ctx.build(t)
    local R = dofile(O.root .. '/tools/radiant.lua')
    local folder = 'lab_' .. name:sub(1, 2) .. '_build'
    local function rel(f) return f:sub(1, 2) == './' and ('build/lab_' .. name:sub(1, 2) .. f:sub(2)) or f end
    local files = {}
    for i, f in ipairs(t.files) do files[i] = rel(f) end
    local build_log = 'build/log_' .. folder .. '.txt'
    -- from the repository: the Tcl script deletes build/<folder> and must not sit inside it
    O.run('cd /d "' .. O.win(O.root) .. '" && "' .. O.radiantc() .. '" "' .. O.win(O.root .. '/scripts/build.tcl') .. '"',
          { ORRERY_NAME = folder, ORRERY_TOP = t.top, ORRERY_SRCS = table.concat(files, ' '), ORRERY_PDC = rel(t.pdc) }, O.root .. '/' .. build_log)
    local twr = R.read(O.root .. '/build', folder, 'twr')
    if not twr then return nil, 'the build produced no timing report: see ' .. build_log end
    local r = R.parse_twr(twr)
    r.path = R.parse_path(twr)
    local mrp = R.read(O.root .. '/build', folder, 'mrp')
    local m = mrp and R.parse_mrp(mrp) or {}
    r.lut, r.reg = m.lut, m.reg
    r.report = 'build/' .. folder .. '/impl_1/' .. folder .. '_impl_1.twr'
    r.log = build_log
    if not r.fmax then return nil, 'the timing report gives no Fmax: see ' .. r.report end
    return r
  end
  function ctx.verdict(out)
    local line
    for l in out:gmatch('[^\r\n]+') do if l:find('LAB PASS', 1, true) or l:find('LAB FAIL', 1, true) then line = l end end
    if out:find('** Error', 1, true) then
      local first = out:match('(%*%* Error[^\r\n]*)')
      return false, (line and line:match('LAB FAIL%s*(.*)') or 'the simulator reported an error') .. '\n    ' .. tostring(first)
    end
    if not line then return false, 'the testbench did not finish (no verdict line)' end
    if line:find('LAB PASS', 1, true) then return true, line:match('LAB PASS%s*(.*)') end
    return false, line:match('LAB FAIL%s*(.*)')
  end
  function ctx.check_answers()
    local answers, sealed = ctx.load('answers.lua'), ctx.load('answers.sealed.lua')
    local keys = {}
    for k in pairs(sealed) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
      if fingerprint(name, k, answers[k]) ~= sealed[k] then
        return false, 'answers.lua: ' .. k .. ' = ' .. tostring(answers[k]) .. ' is not the expected value'
      end
    end
    return true, #keys .. ' answers'
  end
  local ok, pass, message = pcall(def.check, ctx)
  if not ok then return false, tostring(pass), def.title, log end
  return pass, message, def.title, log
end

if #words == 0 then
  print('Labs (luajit tools/lab.lua <number> checks one):')
  for _, name in ipairs(labs()) do
    local def = dofile(O.root .. '/labs/' .. name .. '/lab.lua')
    print(string.format('  %2d  %s', tonumber(name:sub(1, 2)), def.title))
  end
  os.exit(0)
end

local failed = 0
if words[1] == 'all' then
  -- the instructor's regression: every solution passes, and every lab as handed out fails
  for _, name in ipairs(labs()) do
    local s_ok, s_msg = run(name, true)
    local h_ok = run(name, false)
    local good = s_ok and not h_ok
    if not good then failed = failed + 1 end
    print(string.format('%-28s %s   solution %s, starter %s%s', name, good and 'ok  ' or 'FAIL', s_ok and 'passes' or 'FAILS', h_ok and 'PASSES' or 'fails',
      s_ok and '' or ('\n    ' .. tostring(s_msg))))
    io.stdout:flush()
  end
  print(failed == 0 and 'all labs are in order' or (failed .. ' lab(s) not in order'))
else
  local name = find(words[1])
  if opts.seal then seal(name); os.exit(0) end
  local ok, message, title, log = run(name, opts.solution)
  print(string.format('Lab %d, %s%s', tonumber(name:sub(1, 2)), title or name, opts.solution and ' (the instructor\'s solution)' or ''))
  print((ok and 'PASS' or 'FAIL') .. (message and message ~= '' and ('  ' .. message) or ''))
  if log and (not ok or opts.plus) then print('the log of the simulation: ' .. log) end
  if not ok then failed = 1 end
end
os.exit(failed == 0 and 0 or 1)
