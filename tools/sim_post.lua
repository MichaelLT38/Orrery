-- Post-route simulation: the placed and routed netlist of a built design, with its delays.
--
--   luajit tools/sim_post.lua                  npu_cnn with tb/post/tb_post_cnn.sv
--   luajit tools/sim_post.lua npu              with tb/post/tb_post_npu.sv and the flash model
--   luajit tools/sim_post.lua npu_bnn          with tb/post/tb_post_bnn.sv
--   luajit tools/sim_post.lua lutnet           with tb/post/tb_post_lutnet.sv
--   options: --plus +NAME=value   passed to the simulator, for example +EBR_TRACE=u_txq (tb/post/post_checks.sv)
--            --async sck,mosi     input pins without a timing relation to the FPGA's clock
--
-- Steps:
--   1. Radiant's backanno writes the routed design (build/<folder>/impl_1/<folder>_impl_1.udb) as
--      a Verilog netlist and an SDF file with the delays of the slow corner.
--   2. Questa compiles the netlist and the testbench, annotates the delays on the device under
--      test, and runs. The Lattice primitives come from the precompiled library iCE40UP that
--      Radiant's Questa knows by name. (Compiled from source, the netlist's 12,000 cells would
--      exceed what this edition of Questa accepts.) A watcher (tb/post/post_checks.sv) is bound
--      to every block RAM of the netlist; the bind statements are written here from the names
--      that backanno gave the RAM wrappers.
--      Timing checks report, but they do not change a value (+no_notifier). With the notifier a
--      cell answers a violated check by setting its flip-flop to X. That is wrong twice here.
--      At the first clock edge the netlist is still settling from its unknown start, checks fire,
--      and a flip-flop set to X then stays X, because its reset is already asserted and brings
--      no new event. (This made bit 5 of every reply byte unknown in one run.) And the first
--      flip-flop of a synchroniser is expected to see violations; on the chip it settles to 0 or
--      1. Every violation is still in the log, and step 3 fails the run for any that is not of
--      those two kinds.
--      +VCD: the testbench dumps the design during one program run, for the power estimate
--      (tools/power.tcl).
--   3. tools/post_check.lua reads the log (build/post_<folder>/run.log), records the counts in
--      docs/measurements/postroute.lua and gives the verdict:
--      the testbench passed, no block RAM read and wrote one row in the same clock, and the
--      only timing checks that fired are the expected ones. Its header explains which those are.
-- The design must have been built first (tools/build.lua). Exit status: 0 if the run counts.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local opts, words = O.args(arg, { plus = true, async = true })
local known = {
  npu     = { folder = 'npu',       top = 'tb_post_npu',    tb = 'tb/post/tb_post_npu.sv',    extra = { 'tb/common/spiflash_model.sv' } },
  npu_cnn = { folder = 'npu_cnn',   top = 'tb_post_cnn',    tb = 'tb/post/tb_post_cnn.sv',    extra = {} },
  npu_bnn = { folder = 'npu_bnn',   top = 'tb_post_bnn',    tb = 'tb/post/tb_post_bnn.sv',    extra = {} },
  lutnet  = { folder = 'lutnet_hw', top = 'tb_post_lutnet', tb = 'tb/post/tb_post_lutnet.sv', extra = { 'model/lutnet_local/lutnet_in_pkg.sv' } },
}
local k = known[words[1] or 'npu_cnn'] or error('unknown design ' .. tostring(words[1]) .. ' (npu, npu_cnn, npu_bnn, lutnet)', 0)
local design, top = k.folder, k.top
local q, env = O.questa()

local udb = O.root .. '/build/' .. design .. '/impl_1/' .. design .. '_impl_1.udb'
if not O.exists(udb) then error('no routed design at ' .. udb .. '; build it first', 0) end
local work = O.root .. '/build/post_' .. design
O.mkdir(work)
local vo, sdf, log = work .. '/' .. design .. '.vo', work .. '/' .. design .. '.sdf', work .. '/run.log'
os.remove(vo); os.remove(sdf); os.remove(log)

-- 1. netlist and delays (backanno runs inside Radiant's Tcl shell, which sets up its environment)
local tcl = work .. '/backanno.tcl'
O.spit(tcl, 'if {[catch {exec backanno -w -neg -x -sp High-Performance_1.2V -o {' .. vo .. '} {' .. udb .. '}} out]} { puts $out }\nputs $out\n')
O.run('"' .. O.radiantc() .. '" "' .. O.win(tcl) .. '"', nil, work .. '/backanno.log')
if not O.exists(vo) or not O.exists(sdf) then error('backanno wrote no netlist (see ' .. work .. '/backanno.log)', 0) end
print(string.format('netlist  %s  (%.0f KB)', vo, #O.slurp(vo) / 1024))

-- 2. simulate. backanno wraps the library's RAM cell in modules named EBR_B<suffix>: bind a watcher to each
local wrappers, seen = {}, {}
for name in O.slurp(vo):gmatch('\nmodule (EBR_B[%w_]+)') do if not seen[name] then seen[name] = true; wrappers[#wrappers + 1] = name end end
if #wrappers == 0 then error('no block RAM wrapper (module EBR_B...) found in ' .. vo, 0) end
local function bits(name, hi) local t = {}; for i = hi, 0, -1 do t[#t + 1] = name .. i end; return '{' .. table.concat(t, ', ') .. '}' end
local binds = { '// Written by tools/sim_post.lua from the netlist. Do not edit.', 'module post_binds;' }
for _, w in ipairs(wrappers) do
  binds[#binds + 1] = string.format('  bind %s ebr_watch u_watch (.RCLK(RCLK), .RCLKE(RCLKE), .RE(RE), .WCLKE(WCLKE), .WE(WE), .RADDR(%s), .WADDR(%s), .WDATA(%s), .RDATA(%s));',
    w, bits('RADDR', 10), bits('WADDR', 10), bits('WDATA', 15), bits('RDATA', 15))
end
binds[#binds + 1] = 'endmodule'
O.spit(work .. '/post_binds.sv', table.concat(binds, '\n') .. '\n')

local src = { '"' .. O.win(O.root .. '/rtl/pkg/orrery_pkg.sv') .. '"' }
for _, f in ipairs(k.extra) do src[#src + 1] = '"' .. O.win(O.root .. '/' .. f) .. '"' end
for _, f in ipairs{ vo, O.root .. '/tb/post/post_checks.sv', work .. '/post_binds.sv', O.root .. '/' .. k.tb } do src[#src + 1] = '"' .. O.win(f) .. '"' end
O.rmdir(work .. '/work')
-- No -sv: each file is compiled in the language of its extension (the netlist is Verilog).
local compile = table.concat({
  'cd /d "' .. O.win(work) .. '"',
  '"' .. q .. '\\vlib.exe" work',
  '"' .. q .. '\\vlog.exe" -work work "+incdir+' .. O.win(O.root .. '/tb/common') .. '" "+incdir+' .. O.win(O.root .. '/tb/post') .. '" ' .. table.concat(src, ' '),
}, ' && ')
if O.run('(' .. compile .. ')', env, work .. '/compile.log') ~= 0 then io.write(O.slurp(work .. '/compile.log') or ''); error('the netlist or the testbench did not compile', 0) end
print('simulating (several minutes) ... log: ' .. log); io.stdout:flush()
local plus = { '"+ORRERY_ROOT=' .. O.root .. '"', '"+MNIST=' .. O.mnist():gsub('\\', '/') .. '"', '"+VCD=' .. work .. '/' .. design .. '.vcd"' }
if opts.plus then plus[#plus + 1] = '"' .. opts.plus .. '"' end
O.run('cd /d "' .. O.win(work) .. '" && "' .. q .. '\\vsim.exe" -c work.' .. top .. ' work.post_binds -L iCE40UP -sdfmax "/' .. top .. '/dut=' .. sdf ..
      '" +no_notifier ' .. table.concat(plus, ' ') .. ' -do "run -all; quit -f"', env, log)

-- 3. verdict
os.exit(O.run('"' .. O.luajit .. '" "' .. O.win(O.root .. '/tools/post_check.lua') .. '" --log "' .. log .. '" --netlist "' .. vo .. '" --async ' .. (opts.async or 'sck,mosi') ..
                  ' --record "' .. O.win(O.root .. '/docs/measurements/postroute.lua') .. '" --design ' .. design))
