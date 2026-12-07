-- The simulation regression (Questa, the edition that comes with Radiant).
--
--   luajit tools/regress.lua              all 27 runs, about 20 minutes
--   luajit tools/regress.lua tb_seq       one, or several separated by spaces or commas
--
-- Each testbench prints one line "TB_<NAME> PASS" or "TB_<NAME> FAIL". A testbench passes only
-- if it says so and the simulator reported no error: a failed assertion prints "** Error"
-- without necessarily changing the testbench's own count. The output of a failing testbench is
-- kept in build/sim_<tb>.log. The testbenches with real models read MNIST test images
-- (datasets/mnist, see tools/get_mnist.lua).
--
-- Questa's licence allows one simulation at a time, so this must not overlap with
-- tools/sim_post.lua.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local J = O.join

local L = O.src.link
-- the core with the engine-port assertions and the bench that plays the PC on the link
local N = J(O.src.link, O.src.mem, O.src.npu, { 'tb/common/eng_checks.sv', 'tb/common/core_bench.sv' })
-- one engine at the engine port: the engine, the PEs, the requantizer and the bench (no link)
local E = { 'rtl/pkg/orrery_pkg.sv', 'rtl/npu/eng_pkg.sv', 'rtl/npu/mac_acc.sv', 'rtl/npu/mac_pair.sv', 'rtl/npu/requant_unit.sv', 'rtl/mem/ram_dp.sv',
            'rtl/npu/matvec_unit.sv', 'rtl/npu/conv_unit.sv', 'rtl/npu/xnor_unit.sv', 'rtl/npu/argmax_unit.sv', 'tb/common/eng_checks.sv', 'tb/eng/eng_bench.sv' }
-- a whole bitstream at its pins, with the oscillator and the power-on reset of the top level
local T = J(O.src.link, O.src.mem, O.src.npu, { 'rtl/npu/npu_top.sv' })

local tbs = {
  -- parts
  { 'tb_led',             { 'rtl/link/led_activity.sv', 'tb/led/tb_led.sv' },             false, 'status light: hold times of "working" and "ready"' },
  { 'tb_orrery_pkg',      { 'rtl/pkg/orrery_pkg.sv', 'tb/pkg/tb_orrery_pkg.sv' },         false, 'generated interface package: struct layouts, CRC, region limits' },
  { 'tb_mac_acc',         { 'rtl/npu/mac_acc.sv', 'tb/pe/tb_mac_acc.sv' },                true,  'PE: one MAC16 with its own 32-bit accumulator' },
  { 'tb_mac_pair',        { 'rtl/npu/mac_pair.sv', 'tb/pe/tb_mac_pair.sv' },              true,  'PE: one MAC16 in dual 8x8 mode, logic-cell accumulators' },
  { 'tb_ram',             { 'rtl/mem/ram_dp.sv', 'rtl/mem/ram_sp.sv', 'tb/mem/tb_ram.sv' }, true, 'RAM modules on the block RAM model: every shape, read data only after a read' },
  { 'tb_link',            J(L, { 'tb/link/tb_link.sv' }),                                 true,  'host link: framing, CRC, every error code, RUN queue' },
  -- the same at the PC's SPI clock, with the chip's oscillator at its nominal frequency and at both ends of its tolerance
  { 'tb_link_5mhz',       J(L, { 'tb/link/tb_link.sv' }),                                 true,  'host link at the SPI clock of the PC, 5 MHz', { top = 'tb_link', plus = { '+SCK_MHZ=5' } } },
  { 'tb_link_slow_osc',   J(L, { 'tb/link/tb_link.sv' }),                                 true,  'host link at 5 MHz with the oscillator 10 % slow', { top = 'tb_link', plus = { '+SCK_MHZ=5', '+CLK_MHZ=21.6' } } },
  { 'tb_link_fast_osc',   J(L, { 'tb/link/tb_link.sv' }),                                 true,  'host link at 5 MHz with the oscillator 10 % fast', { top = 'tb_link', plus = { '+SCK_MHZ=5', '+CLK_MHZ=26.4' } } },
  -- engines at the engine port
  { 'tb_eng_argmax',      J(E, { 'tb/eng/tb_eng_argmax.sv' }),                            true,  'ARGMAX engine; illegal operands refused' },
  { 'tb_eng_matvec',      J(E, { 'tb/eng/tb_eng_matvec.sv' }),                            true,  'MATVEC engine on mac_acc PEs, random layers; illegal operands' },
  { 'tb_eng_matvec_pair', J(E, { 'tb/eng/tb_eng_matvec.sv' }),                            true,  'MATVEC engine on mac_pair PEs, with dual mode' },
  { 'tb_eng_conv',        J(E, { 'tb/eng/tb_eng_conv.sv' }),                              true,  'CONV engine on mac_acc PEs, with and without pooling' },
  { 'tb_eng_conv_pair',   J(E, { 'tb/eng/tb_eng_conv.sv' }),                              true,  'CONV engine on mac_pair PEs' },
  { 'tb_eng_bnn',         J(E, { 'tb/eng/tb_eng_bnn.sv' }),                               true,  'BNN engine, hidden and output layers; illegal operands' },
  -- the core through the link
  { 'tb_mem',             J(N, { 'tb/core/tb_mem.sv' }),                                  true,  'every region and the registers' },
  { 'tb_seq',             J(N, { 'tb/core/tb_seq.sv' }),                                  true,  'programs, result codes, queue, staging, busy rules' },
  { 'tb_boot',            J(N, { 'tb/common/spiflash_model.sv', 'tb/core/tb_boot.sv' }),  true,  'boot from flash, self test, unusable images refused' },
  { 'tb_mlp',             J(N, { 'tb/core/tb_mlp.sv' }),                                  true,  'exported MLP: single, dual, 16-bit accumulators, streaming' },
  { 'tb_cnn',             J(N, { 'tb/core/tb_cnn.sv' }),                                  true,  'exported CNN: digit, pooled map, logits' },
  { 'tb_bnn',             J(N, { 'tb/core/tb_bnn.sv' }),                                  true,  'exported binarized network: digit, hidden bits, scores' },
  { 'tb_lutnet',          J(L, O.src.lutnet, { 'tb/lutnet/tb_lutnet.sv' }),               true,  'LUT network on MNIST images against the Lua model' },
  -- a bitstream at its pins. tools/sim_post.lua runs these same benches on the routed netlists.
  { 'tb_post_npu',        J(T, { 'tb/common/spiflash_model.sv', 'tb/post/tb_post_npu.sv' }), true, 'npu through its pins: boot from flash, staging banks, dual mode, refusals' },
  { 'tb_post_cnn',        J(T, { 'rtl/npu/npu_cnn_top.sv', 'tb/post/tb_post_cnn.sv' }),   true,  'npu_cnn through its pins: registers, a small CNN, refusals' },
  { 'tb_post_bnn',        J(T, { 'rtl/npu/npu_bnn_top.sv', 'tb/post/tb_post_bnn.sv' }),   true,  'npu_bnn through its pins: registers, a small binarized network, refusals' },
  { 'tb_post_lutnet',     J(L, O.src.lutnet, { 'rtl/lutnet/lutnet_top.sv', 'tb/post/tb_post_lutnet.sv' }), true, 'lutnet through its pins: MNIST images, scores, refusals' },
  -- a Fomu design through USB, with the USB host model of the usb_cdc project (tb/fomu, MIT licence)
  { 'tb_fomu',            J(O.src.link, O.src.mem, O.src.npu, O.src.usb, O.src.fomu,
                            { 'rtl/fomu/fomu_npu_top.sv', 'rtl/fomu/fomu_wrappers.sv', 'tb/fomu/tb_fomu.sv' }), true,
                          'fomu_bnn through USB: enumeration, ECHO, READ, WRITE, RUN, frames back to back' },
}
local by_name = {}
for _, t in ipairs(tbs) do by_name[t[1]] = t end

local sel = {}
for _, a in ipairs(arg) do for name in a:gmatch('[^,%s]+') do sel[#sel + 1] = name end end
if #sel == 0 then for _, t in ipairs(tbs) do sel[#sel + 1] = t[1] end end

local fail, t0 = 0, O.clock()
for _, name in ipairs(sel) do
  local t = by_name[name]
  if not t then io.stderr:write('unknown testbench ' .. name .. '\n'); os.exit(2) end
  local extra = {}
  for _, f in ipairs(t[2]) do
    if f:find('eng_checks', 1, true) then extra = { 'eng_checks' } end
  end
  if #extra > 0 then for _, f in ipairs(t[2]) do if f:find('npu_core', 1, true) then extra = { 'eng_checks', 'core_checks' } end end end
  local how = t[5] or {}
  local out = O.simulate{ top = how.top or name, name = name, files = t[2], lattice = t[3], extra_tops = extra, plusargs = how.plus }
  local verdict
  for line in out:gmatch('[^\r\n]+') do if line:find('TB_[%w_]+ PASS') or line:find('TB_[%w_]+ FAIL') then verdict = line end end
  local ok = verdict and verdict:find(' PASS') and not out:find('** Error', 1, true)
  local log = O.root .. '/build/sim_' .. name .. '.log'
  if ok then os.remove(log) else fail = fail + 1; O.spit(log, out) end       -- a log on disk always belongs to a failing run
  print(string.format('%-18s %-5s %s', name, ok and 'PASS' or 'FAIL', t[4]))
  io.stdout:flush()
end
print(string.format('%d of %d passed in %.0f s%s', #sel - fail, #sel, O.clock() - t0, fail > 0 and '  (logs: build/sim_<tb>.log)' or ''))

-- the simulations test the sources; are the published bitstreams built from these same sources?
local chk, code = O.capture('"' .. O.luajit .. '" "' .. O.win(O.root .. '/tools/check_bitstreams.lua') .. '" --quiet')
if code ~= 0 then print('warning: published bitstreams are out of date with these sources:'); io.write(chk) end
os.exit(fail)
