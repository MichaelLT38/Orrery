-- Builds bitstreams with Radiant: Synplify Pro, map, place and route, bitstream.
--
--   luajit tools/build.lua npu                    one target: npu, npu_bnn, npu_cnn, lutnet
--   luajit tools/build.lua all --publish          all four, then copy them to bitstreams/
--   luajit tools/build.lua all --publish --no-build    publish what is already in build/
--
-- Output: build/<folder>/impl_1/<folder>_impl_1.bin and the reports beside it. About five minutes
-- per NPU target and seven for lutnet. --publish copies the .bin to bitstreams/<target>.bin and
-- records it in bitstreams/BUILD_INFO.txt with a fingerprint of its sources (tools/orrery.lua).
--
-- For experiments with the LUT network:
--   luajit tools/build.lua lutnet --model build/lutx/w16 --as lutx_w16 --map-only
-- builds the LUT-network design with the model in another folder (its lutnet_gen.sv and
-- lutnet_in_pkg.sv) into build/lutx_w16 and stops after synthesis and map. tools/seeds.lua then
-- places and routes it with several seeds. Such a build is never published.
--
-- The Radiant steps themselves are in scripts/build.tcl (and tools/map_only.tcl).
local here = (arg[0]:gsub('[^/\\]+$', ''))
local O = dofile(here .. 'orrery.lua')
local R = dofile(here .. 'radiant.lua')
local opts, words = O.args(arg, { model = true, as = true })
local target = words[1]
if not target or (target ~= 'all' and not O.targets[target]) then
  io.stderr:write('usage: luajit tools/build.lua <target>|all [--publish] [--no-build]\ntargets: ' .. table.concat(O.target_order, ', ') .. '\n'); os.exit(2)
end
if opts.model and (target ~= 'lutnet' or not opts.as) then error('--model goes with the target lutnet and needs --as <name>', 0) end
if opts.publish and (opts.model or opts['map-only']) then error('an experimental or map-only build cannot be published', 0) end

local function summary(folder)
  local s = R.read(O.root .. '/build', folder, 'mrp'); local m = s and R.parse_mrp(s) or {}
  s = R.read(O.root .. '/build', folder, 'twr');       local t = s and R.parse_twr(s) or {}
  local fmax = t.fmax and string.format('%.2f', t.fmax) or '?'
  if t.clocks and #t.clocks > 1 then
    local c = {}
    for k, x in ipairs(t.clocks) do c[k] = string.format('%.2f (%s, %.0f)', x.fmax, x.name, x.target) end
    fmax = table.concat(c, ', ')
  end
  return string.format('LUT4 %s of %s (%s) | DSP %s | EBR %s | SPRAM %s | Fmax %s MHz', m.lut or '?', m.lut_of or '?',
    m.lut and string.format('%.0f %%', 100 * m.lut / m.lut_of) or '?', m.dsp or '?', m.ebr or '?', m.spram or '?', fmax)
end

local list = target == 'all' and O.target_order or { target }
local results = {}
for _, t in ipairs(list) do
  local cfg = O.targets[t]
  local folder, srcs = cfg.build, O.rtl(t)
  local hash = O.source_hash(t)                              -- taken before the build: what went in
  if opts.model then
    folder = opts.as
    local m = opts.model:gsub('\\', '/'):gsub('/$', '')
    for i, f in ipairs(srcs) do srcs[i] = f:gsub('^model/lutnet_local/', m .. '/') end
  end
  local log = O.root .. '/build/log_' .. folder .. '.txt'
  O.mkdir(O.root .. '/build')
  local t0 = O.clock()
  if not opts['no-build'] then
    print(string.format('building %s (%s) ... log: build/log_%s.txt', t, cfg.what, folder)); io.stdout:flush()
    local tcl = opts['map-only'] and (O.root .. '/tools/map_only.tcl') or (O.root .. '/scripts/build.tcl')
    -- run from the repository: the Tcl script deletes build/<folder> and must not sit inside it
    O.run('cd /d "' .. O.win(O.root) .. '" && "' .. O.radiantc() .. '" "' .. O.win(tcl) .. '"',
          { ORRERY_NAME = folder, ORRERY_TOP = cfg.top, ORRERY_SRCS = table.concat(srcs, ' '), ORRERY_PDC = cfg.pdc,
            ORRERY_DEV = cfg.dev or 'iCE40UP5K-SG48I', ORRERY_WARMBOOT = cfg.board == 'fomu' and '1' or '0' }, log)
  end
  local impl = O.root .. '/build/' .. folder .. '/impl_1/' .. folder .. '_impl_1'
  local made = opts['map-only'] and (impl .. '_map.udb') or (impl .. '.bin')
  if not O.exists(made) then
    error(string.format('%s failed after %.0f min; see build/log_%s.txt and build/%s/impl_1/*.par', t, (O.clock() - t0) / 60, folder, folder), 0)
  end
  -- Every RAM of these designs is an instance of the block RAM primitive (rtl/mem/ram_dp.sv).
  -- Synplify reports FX107 for each RAM it infers. With none written as an array, an FX107 means
  -- that Synplify built a RAM on its own, from a delay line or a ring of registers, and such a
  -- RAM reads and writes one address in every clock, which the device does not define. The
  -- bitstream exists at this point, but it must not be used.
  local srr = R.read(O.root .. '/build', folder, 'srr')
  local rw = srr and R.parse_srr(srr).rw or {}
  if #rw > 0 then
    error(string.format('%s: Synplify inferred %d RAM(s) (FX107 in the synthesis log): %s. Keep the registers out of a RAM with ' ..
      'syn_srlstyle = "registers", or use ram_dp.', t, #rw, table.concat(rw, ', ')), 0)
  end
  local s = summary(folder)
  print(string.format('  ok in %.1f min: %s', (O.clock() - t0) / 60, s))
  results[#results + 1] = { target = t, bin = impl .. '.bin', summary = s, hash = hash, what = cfg.what }
end

if opts.publish then
  O.mkdir(O.root .. '/bitstreams')
  -- BUILD_INFO.txt: one line per bitstream; the lines of targets not built this time are kept
  local info, lines = O.root .. '/bitstreams/BUILD_INFO.txt', {}
  for line in (O.slurp(info) or ''):gmatch('[^\r\n]+') do
    local name = line:match('^([%w_]+)%s+|')
    if name then lines[name] = line end
  end
  local commit = O.capture('git -C "' .. O.win(O.root) .. '" rev-parse --short HEAD'):match('%x+') or '?'
  local dirty = O.capture('git -C "' .. O.win(O.root) .. '" status --porcelain -- rtl constraints model/lutnet_local model/lutnet_fomu scripts/build.tcl')
  if dirty:find('%S') then commit = commit .. '+changes' end
  for _, r in ipairs(results) do
    -- Say whether the hardware changed. A bitstream with the same configuration data as the one
    -- it replaces is the same circuit, and what was verified on the board still holds.
    local dest = O.root .. '/bitstreams/' .. r.target .. '.bin'
    local new, old = O.slurp(r.bin), O.slurp(dest)
    print(string.format('  %-11s %s', r.target, not old and 'first publication'
      or O.bitstream_body(old) == O.bitstream_body(new) and 'the same configuration data as the bitstream it replaces'
      or 'configuration data changed: run the board test (luajit host/cli.lua board-test)'))
    O.spit(dest, new)
    lines[r.target] = string.format('%-11s | %s | %s | %s | commit %s | src %s', r.target, os.date('%Y-%m-%d'), r.summary, r.what, commit, r.hash)
  end
  local out = {
    '# Bitstreams for the UPduino 3.0 (iCE40UP5K-SG48) and, named fomu_*, for the Fomu PVT (iCE40UP5K-UWG30).',
    '# Write one to the board with: luajit host/cli.lua program <name>',
    '# name | built | cells and memories | Fmax (slow corner, 100 C; the design runs at 24 MHz) | contents | git commit | src = fingerprint of the sources (tools/check_bitstreams.lua)',
  }
  for _, t in ipairs(O.target_order) do if lines[t] then out[#out + 1] = lines[t] end end
  O.spit(info, table.concat(out, '\n') .. '\n')
  print(string.format('published to bitstreams/ (%d file(s)); see bitstreams/BUILD_INFO.txt', #results))
end
