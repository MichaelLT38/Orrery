-- Runs one testbench with Questa and shows what it printed.
--
--   luajit tools/sim.lua --top tb_ram [--lattice] [--extra-tops eng_checks] [--plus +NAME=value] file.sv ...
--
-- Files are relative to the repository. tools/regress.lua knows the file lists of all
-- testbenches; this tool is for a testbench that is being written.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local opts, files = O.args(arg, { top = true, ['extra-tops'] = true, plus = true })
if not opts.top or #files == 0 then io.stderr:write('usage: luajit tools/sim.lua --top MODULE [--lattice] file.sv ...\n'); os.exit(2) end
local extra, plus = {}, {}
for x in (opts['extra-tops'] or ''):gmatch('[^,]+') do extra[#extra + 1] = x end
if opts.plus then plus[1] = opts.plus end
local out, code = O.simulate{ top = opts.top, files = files, lattice = opts.lattice, extra_tops = extra, plusargs = plus }
io.write(out)
os.exit(code)
