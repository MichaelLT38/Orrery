-- What the build and test tools share: where things are on this PC, which source files make up
-- each design, and the fingerprint that ties a published bitstream to its sources.
--
--   local O = dofile('tools/orrery.lua')        (the tools find it next to themselves)
--
-- Every location can be overridden with an environment variable:
--   ORRERY_RADIANT   Radiant's folder                default: the newest C:\lscc\radiant\<version>
--   ORRERY_MNIST     folder with the MNIST IDX files  default: <repository>\datasets\mnist
--   ORRERY_MSYS_BIN  folder with the gcc runtime DLLs that the Torch build needs
--                                                     default: C:\msys64\ucrt64\bin
local ffi = require 'ffi'
local bit = require 'bit'
local O = {}

-- ---------------- small helpers ----------------
function O.win(p) return (p:gsub('/', '\\')) end
function O.exists(p) local f = io.open(p, 'rb'); if f then f:close(); return true end; return false end
function O.slurp(p) local f = io.open(p, 'rb'); if not f then return nil end; local s = f:read('*a'); f:close(); return s end
function O.spit(p, s) local f = assert(io.open(p, 'wb'), 'cannot write ' .. p); f:write(s); f:close() end
function O.mkdir(p) os.execute('mkdir "' .. O.win(p) .. '" 2>nul') end
function O.rmdir(p) os.execute('rmdir /s /q "' .. O.win(p) .. '" 2>nul') end
function O.remove(p) os.remove(p) end
function O.list(dir, pattern)
  local t, p = {}, io.popen('dir /b "' .. O.win(dir) .. '" 2>nul')
  for name in p:lines() do if not pattern or name:match(pattern) then t[#t + 1] = name end end
  p:close()
  return t
end
function O.is_dir(p) return os.execute('if exist "' .. O.win(p) .. '\\" (exit 0) else (exit 1)') == 0 end

-- Runs a command line and returns its exit code. `env` is a table of variables for that command
-- only. With `log`, everything the command prints goes to that file.
function O.run(cmd, env, log)
  local parts = {}
  for k, v in pairs(env or {}) do parts[#parts + 1] = 'set "' .. k .. '=' .. v .. '"' end
  parts[#parts + 1] = cmd .. (log and (' > "' .. O.win(log) .. '" 2>&1') or '')
  -- The outer pair of quotes is for cmd.exe: it removes the first and the last quote of a
  -- command line that begins with one, and would otherwise take them from a quoted program path.
  local code = os.execute('"' .. table.concat(parts, '&& ') .. '"')
  if code == true then code = 0 end
  return code or 1
end
-- Runs a command and returns what it printed, and its exit code.
function O.capture(cmd, env)
  local log = os.tmpname()
  if not log:find('[/\\]') or log:sub(1, 1) == '\\' then log = (os.getenv('TEMP') or '.') .. '\\orrery' .. log:gsub('[/\\]', '_') end
  local code = O.run(cmd, env, log)
  local out = O.slurp(log) or ''
  os.remove(log)
  return out, code
end

ffi.cdef [[ void Sleep(unsigned long ms); unsigned long GetTickCount(void); int _putenv_s(const char *name, const char *value); ]]
function O.sleep(ms) ffi.C.Sleep(ms) end
function O.clock() return tonumber(ffi.C.GetTickCount()) / 1000 end
-- sets an environment variable of this process; the programs it starts inherit it
function O.setenv(name, value) ffi.C._putenv_s(name, value) end
-- the interpreter that runs this script, for starting another tool
O.luajit = (arg and arg[-1]) or 'luajit'

-- options of the form --name value and --flag; everything else is a word
function O.args(argv, with_value)
  local opts, words, i = {}, {}, 1
  while argv[i] do
    local a = argv[i]
    if a:sub(1, 2) == '--' then
      local k = a:sub(3)
      if with_value[k] then opts[k] = argv[i + 1]; i = i + 1 else opts[k] = true end
    else words[#words + 1] = a end
    i = i + 1
  end
  return opts, words
end

-- ---------------- places ----------------
-- The repository is the folder above this file's folder, as a full path: the tools change
-- directory when they start other programs.
do
  local script = arg and arg[0] or 'tools/orrery.lua'
  if not script:match('^%a:[/\\]') and not script:match('^[/\\][/\\]') then
    local h = io.popen('cd'); local cwd = h:read('*l'); h:close()
    script = cwd .. '\\' .. script
  end
  O.root = script:gsub('\\', '/'):gsub('/%./', '/'):match('^(.*)/tools/[^/]+$')
  if not O.root then
    -- a script outside tools/ that was started from the repository's folder
    local h = io.popen('cd'); local cwd = h:read('*l'); h:close()
    if O.exists(cwd .. '\\tools\\orrery.lua') then O.root = cwd:gsub('\\', '/') end
  end
  if not O.root then error('cannot find the repository from ' .. script .. ' (start the script in the repository\'s folder)', 0) end
end

function O.radiant()
  local env = os.getenv('ORRERY_RADIANT')
  if env then return env end
  local best, best_key
  for _, name in ipairs(O.list('C:\\lscc\\radiant')) do
    if O.exists('C:\\lscc\\radiant\\' .. name .. '\\bin\\nt64\\radiantc.exe') then
      local key = {}
      for n in name:gmatch('%d+') do key[#key + 1] = string.format('%06d', tonumber(n)) end
      key = table.concat(key, '.')
      if not best or key > best_key then best, best_key = name, key end
    end
  end
  if not best then error('Radiant not found under C:\\lscc\\radiant (set ORRERY_RADIANT to its folder)', 0) end
  return 'C:\\lscc\\radiant\\' .. best
end
function O.radiantc() return O.radiant() .. '\\bin\\nt64\\radiantc.exe' end
-- Questa's folder, and the environment its licence needs
function O.questa()
  local rad = O.radiant()
  local env = {}
  if not os.getenv('SALT_LICENSE_SERVER') and O.exists(rad .. '\\license\\license.dat') then env.SALT_LICENSE_SERVER = rad .. '\\license\\license.dat' end
  return rad .. '\\questasim\\win64', env
end
function O.mnist() return os.getenv('ORRERY_MNIST') or (O.root .. '/datasets/mnist') end

-- ---------------- the designs and their sources ----------------
O.src = {
  link   = { 'rtl/pkg/orrery_pkg.sv', 'rtl/mem/ram_dp.sv', 'rtl/link/fifo_sync.sv', 'rtl/link/spi_phy.sv', 'rtl/link/stream_phy.sv', 'rtl/link/link_framer.sv',
             'rtl/link/link_core.sv', 'rtl/link/regs_unit.sv', 'rtl/link/led_activity.sv' },
  mem    = { 'rtl/mem/wmem.sv', 'rtl/mem/ram_sp.sv', 'rtl/mem/mem_sys.sv' },           -- ram_dp.sv is in link: the FIFO uses it
  npu    = { 'rtl/npu/eng_pkg.sv', 'rtl/npu/mac_acc.sv', 'rtl/npu/mac_pair.sv', 'rtl/npu/requant_unit.sv', 'rtl/npu/matvec_unit.sv',
             'rtl/npu/conv_unit.sv', 'rtl/npu/xnor_unit.sv', 'rtl/npu/argmax_unit.sv', 'rtl/npu/seq_unit.sv', 'rtl/npu/boot_unit.sv',
             'rtl/npu/npu_core.sv' },
  lutnet = { 'model/lutnet_local/lutnet_in_pkg.sv', 'model/lutnet_local/lutnet_gen.sv', 'rtl/lutnet/lutnet_core.sv' },
  -- the USB serial port of the Fomu designs (MIT licence, rtl/fomu/usb_cdc/README.md), and the
  -- parts of the Fomu designs around it
  usb    = { 'rtl/fomu/usb_cdc/usb_cdc.v', 'rtl/fomu/usb_cdc/sie.v', 'rtl/fomu/usb_cdc/phy_rx.v', 'rtl/fomu/usb_cdc/phy_tx.v',
             'rtl/fomu/usb_cdc/ctrl_endp.v', 'rtl/fomu/usb_cdc/bulk_endp.v', 'rtl/fomu/usb_cdc/in_fifo.v', 'rtl/fomu/usb_cdc/out_fifo.v' },
  fomu   = { 'rtl/fomu/fomu_usb.sv', 'rtl/fomu/fomu_board.sv' },
}
-- the sources of a LUT network in the folder of its model
function O.lutnet_src(model)
  return { model .. '/lutnet_in_pkg.sv', model .. '/lutnet_gen.sv', 'rtl/lutnet/lutnet_core.sv' }
end
-- The bitstreams: build folder, top module, extra sources, constraints, what it is. The Fomu
-- designs (board = 'fomu') are for the Fomu PVT's iCE40UP5K-UWG30 (dev) and link through USB; their
-- constraints are written by tools/fomu_pdc.lua.
local FOMU_DEV = 'iCE40UP5K-UWG30ITR'
O.targets = {
  npu     = { build = 'npu',       top = 'npu_top',     extra = { 'rtl/npu/npu_top.sv' },                            pdc = 'constraints/npu_upduino3.pdc',      what = 'INT8 MLP + flash boot (default)' },
  npu_bnn = { build = 'npu_bnn',   top = 'npu_bnn_top', extra = { 'rtl/npu/npu_top.sv', 'rtl/npu/npu_bnn_top.sv' },  pdc = 'constraints/npu_wrap_upduino3.pdc', what = 'binarized XNOR-popcount network' },
  npu_cnn = { build = 'npu_cnn',   top = 'npu_cnn_top', extra = { 'rtl/npu/npu_top.sv', 'rtl/npu/npu_cnn_top.sv' },  pdc = 'constraints/npu_wrap_upduino3.pdc', what = 'CNN: systolic conv + MATVEC' },
  lutnet  = { build = 'lutnet_hw', top = 'lutnet_top',  extra = { 'rtl/lutnet/lutnet_top.sv' },                      pdc = 'constraints/lutnet_upduino3.pdc',   what = 'LUT-native network (no weights)',
                lutnet = 'model/lutnet_local' },
  fomu_npu    = { build = 'fomu_npu',    top = 'fomu_npu_top',    extra = { 'rtl/fomu/fomu_npu_top.sv' }, pdc = 'constraints/fomu_pvt_direct.pdc',
                  board = 'fomu', dev = FOMU_DEV, what = 'Fomu: INT8 MLP, two images per pass, staging' },
  fomu_bnn    = { build = 'fomu_bnn',    top = 'fomu_bnn_top',    extra = { 'rtl/fomu/fomu_npu_top.sv', 'rtl/fomu/fomu_wrappers.sv' }, pdc = 'constraints/fomu_pvt_wrap.pdc',
                  board = 'fomu', dev = FOMU_DEV, what = 'Fomu: binarized XNOR-popcount network' },
  fomu_cnn    = { build = 'fomu_cnn',    top = 'fomu_cnn_top',    extra = { 'rtl/fomu/fomu_npu_top.sv', 'rtl/fomu/fomu_wrappers.sv' }, pdc = 'constraints/fomu_pvt_wrap.pdc',
                  board = 'fomu', dev = FOMU_DEV, what = 'Fomu: CNN, systolic conv + MATVEC' },
  fomu_lutnet = { build = 'fomu_lutnet', top = 'fomu_lutnet_top', extra = { 'rtl/fomu/fomu_lutnet_top.sv' }, pdc = 'constraints/fomu_pvt_direct.pdc',
                  board = 'fomu', dev = FOMU_DEV, what = 'Fomu: the smaller LUT network of model/lutnet_fomu', lutnet = 'model/lutnet_fomu' },
}
O.target_order = { 'npu', 'npu_bnn', 'npu_cnn', 'lutnet', 'fomu_npu', 'fomu_bnn', 'fomu_cnn', 'fomu_lutnet' }

function O.join(...)
  local t = {}
  for _, list in ipairs{ ... } do for _, v in ipairs(list) do t[#t + 1] = v end end
  return t
end
-- the SystemVerilog sources of a target
function O.rtl(t)
  local cfg = O.targets[t]
  local link = cfg.board == 'fomu' and O.join(O.src.link, O.src.usb, O.src.fomu) or O.src.link
  if cfg.lutnet then return O.join(link, O.lutnet_src(cfg.lutnet), cfg.extra) end
  return O.join(link, O.src.mem, O.src.npu, cfg.extra)
end
-- every file that goes into a target's bitstream: the build uses exactly this list
function O.target_sources(t) return O.join(O.rtl(t), { O.targets[t].pdc, 'scripts/build.tcl' }) end

-- ---------------- simulation ----------------
-- Compiles and runs one testbench with Questa (the edition that comes with Radiant), in
-- build/sim_<top>. Returns everything the tools printed.
--   t.top        the testbench module
--   t.name       the run's name, if one testbench is run in several ways (default: t.top)
--   t.files      source files, relative to the repository
--   t.lattice    take the Lattice primitives (SP256K, PDP4K, MAC16, ...) from iCE40UP, the precompiled
--                library that Radiant's Questa knows by name. (Compiling the models from source
--                with -sv would fail: RAM40_4K.v uses "do" as a name, which SystemVerilog reserves.)
--   t.extra_tops more top-level modules to load, for example eng_checks, which holds bind statements
--   t.plusargs   more +name=value arguments
-- Every testbench gets +ORRERY_ROOT=<repository> and +MNIST=<folder>. tb/common and tb/post are on
-- the include path.
function O.simulate(t)
  local q, env = O.questa()
  local work = O.root .. '/build/sim_' .. (t.name or t.top)
  O.mkdir(O.root .. '/build'); O.mkdir(work)
  O.rmdir(work .. '/work')           -- an empty library every time: a deleted module must not linger in it
  local files = {}
  for _, f in ipairs(t.files) do files[#files + 1] = '"' .. O.win(O.root .. '/' .. f) .. '"' end
  local tops = { 'work.' .. t.top }
  for _, x in ipairs(t.extra_tops or {}) do tops[#tops + 1] = 'work.' .. x end
  local plus = { '"+ORRERY_ROOT=' .. O.root .. '"', '"+MNIST=' .. O.mnist():gsub('\\', '/') .. '"' }
  for _, p in ipairs(t.plusargs or {}) do plus[#plus + 1] = '"' .. p .. '"' end
  local log = work .. '/sim.log'
  local cmd = table.concat({
    'cd /d "' .. O.win(work) .. '"',
    '"' .. q .. '\\vlib.exe" work',
    '"' .. q .. '\\vlog.exe" -sv -work work "+incdir+' .. O.win(O.root .. '/tb/common') .. '" "+incdir+' .. O.win(O.root .. '/tb/post') .. '" "+incdir+' .. O.win(O.root .. '/tb/fomu') .. '" ' .. table.concat(files, ' '),
    -- vopt-10717: a bind names a module that this simulation does not contain (for example conv_unit
    -- in a build without the conv engine). Expected when one checker file serves every testbench.
    '"' .. q .. '\\vsim.exe" -c ' .. table.concat(tops, ' ') .. (t.lattice and ' -L iCE40UP' or '') .. (#tops > 1 and ' -suppress 10717' or '') ..
      ' ' .. table.concat(plus, ' ') .. ' -do "run -all; quit -f"',
  }, ' && ')
  local code = O.run('(' .. cmd .. ')', env, log)
  return O.slurp(log) or '', code
end

-- ---------------- SHA-256 ----------------
local band, bor, bxor, bnot, rshift, lshift, ror, tobit = bit.band, bit.bor, bit.bxor, bit.bnot, bit.rshift, bit.lshift, bit.ror, bit.tobit
local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2 }
function O.sha256(msg)
  local h = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
  local len = #msg
  -- padding: a 1 bit, zeros, and the length in bits as 64 bits, to a multiple of 64 bytes
  local pad = 64 - (len + 9) % 64
  if pad == 64 then pad = 0 end
  msg = msg .. '\128' .. string.rep('\0', pad) .. string.char(0, 0, 0, math.floor(len / 536870912) % 256,
        math.floor(len / 2097152) % 256, math.floor(len / 8192) % 256, math.floor(len / 32) % 256, (len * 8) % 256)
  local data = ffi.cast('const uint8_t*', msg)
  local w = ffi.new('int32_t[64]')
  for off = 0, #msg - 64, 64 do
    for i = 0, 15 do
      local p = off + 4 * i
      w[i] = bor(lshift(data[p], 24), lshift(data[p + 1], 16), lshift(data[p + 2], 8), data[p + 3])
    end
    for i = 16, 63 do
      local s0 = bxor(ror(w[i - 15], 7), ror(w[i - 15], 18), rshift(w[i - 15], 3))
      local s1 = bxor(ror(w[i - 2], 17), ror(w[i - 2], 19), rshift(w[i - 2], 10))
      w[i] = tobit(w[i - 16] + s0 + w[i - 7] + s1)
    end
    local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
    for i = 0, 63 do
      local s1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
      local ch = bxor(band(e, f), band(bnot(e), g))
      local t1 = tobit(hh + s1 + ch + K[i + 1] + w[i])
      local s0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
      local maj = bxor(band(a, b), band(a, c), band(b, c))
      local t2 = tobit(s0 + maj)
      hh, g, f, e, d, c, b, a = g, f, e, tobit(d + t1), c, b, a, tobit(t1 + t2)
    end
    h[1], h[2], h[3], h[4] = tobit(h[1] + a), tobit(h[2] + b), tobit(h[3] + c), tobit(h[4] + d)
    h[5], h[6], h[7], h[8] = tobit(h[5] + e), tobit(h[6] + f), tobit(h[7] + g), tobit(h[8] + hh)
  end
  local out = {}
  for i = 1, 8 do out[i] = bit.tohex(h[i]) end
  return table.concat(out)
end

-- Fingerprint of a target's sources: the first 12 hex digits of the SHA-256 over each file's
-- path and text. Line endings are normalised and a byte-order mark is dropped, so a checkout with
-- CRLF or LF gives the same value. `build.lua --publish` records it in bitstreams/BUILD_INFO.txt
-- and `check_bitstreams.lua` computes it again to find a bitstream older than its sources.
function O.source_hash(t)
  local parts = {}
  for _, rel in ipairs(O.target_sources(t)) do
    local text = O.slurp(O.root .. '/' .. rel)
    if text then
      if text:sub(1, 3) == '\239\187\191' then text = text:sub(4) end
      text = text:gsub('\r\n', '\n')
    else text = '<missing>' end
    parts[#parts + 1] = rel .. '\n' .. text .. '\n'
  end
  return O.sha256(table.concat(parts)):sub(1, 12)
end

-- The configuration data of a bitstream file: everything from the synchronisation word
-- (7E AA 99 7E) on. Before it the file holds a comment with the part and the date and time of
-- the build. Two builds of the same sources differ in the time and in no other byte, so this is
-- what to compare.
function O.bitstream_body(bytes)
  local at = bytes:find('\126\170\153\126', 1, true)
  return at and bytes:sub(at) or bytes
end

return O
