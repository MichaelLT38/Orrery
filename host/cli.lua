-- Orrery command line.
--
--   luajit host/cli.lua <command> [options]
--
--   list                         FTDI devices, and Fomus, on this PC
--   id                           which design is on the board
--   status                       the registers: what the bitstream contains, boot result, counters
--   echo [bytes]                 link test (default 255 bytes)
--   bench [frames]               link throughput (default 200 frames of 255 bytes)
--   memtest                      write and read back the weight memory and both activation buffers
--   program <design | file.bin>  write a bitstream to the board and start it (design: npu, npu_bnn,
--                                npu_cnn, lutnet; on a Fomu these name the fomu_* bitstreams)
--   flash-model                  write model/mlp/flash_model.bin at flash address 0x100000 (UPduino)
--   run [options]                classify the MNIST test set on the design that is on the board
--        --images N              how many images (default 10000)
--        --dual | --acc16 | --stream   INT8 design: two images per run / 16-bit accumulators / streaming
--        --no-load               use the model the chip booted from flash
--   layers [--images N]          run images layer by layer on the design that is on the board and
--                                compare every output and every sum with the reference model
--   board-test [--images N] [--only DESIGN] [--layers N] [--record FILE]
--                                write each design in turn (or one: npu, npu_bnn, npu_cnn, lutnet),
--                                check its predictions against the Lua predictions, and check
--                                every layer on N images (default 200)
--   check-models [--images N]    run the plain-Lua reference models against the golden files (no board)
--   im2col [--record FILE]       experiment on the CNN design: the conv layer on the conv engine, and
--                                the same layer as im2col on the MATVEC engine
--
-- Common options:
--   --board upduino | fomu       which board (default: a UPduino if one is plugged in, else a Fomu)
--   --clock-div N                UPduino: SPI clock = 60 / (2 (1 + N)) MHz (default 5 = 5 MHz)
local root = (arg[0] or ''):gsub('\\', '/'):match('^(.*)/host/cli%.lua$') or '.'
package.path = root .. '/host/?.lua;' .. root .. '/?.lua;' .. package.path

local ftdi  = require 'orrery.ftdi'
local link  = require 'orrery.link'
local npu   = require 'orrery.npu'
local flash = require 'orrery.flash'
local mnist = require 'orrery.mnist'
local board = require 'orrery.board'

-- ---------------- arguments ----------------
local command = arg[1]
local opts, words = {}, {}
do
  local i = 2
  while arg[i] do
    local a = arg[i]
    if a == '--images' or a == '--clock-div' or a == '--index' or a == '--layers' then opts[a:sub(3)] = tonumber(arg[i + 1]); i = i + 1
    elseif a == '--only' then opts.only = arg[i + 1]; i = i + 1
    elseif a == '--board' then opts.board = arg[i + 1]; i = i + 1
    elseif a == '--record' then opts.record = arg[i + 1]; i = i + 1
    elseif a:sub(1, 2) == '--' then opts[a:sub(3)] = true
    else words[#words + 1] = a end
    i = i + 1
  end
end

local function printf(...) io.write(string.format(...), '\n'); io.flush() end
local function slurp(path) return npu.slurp(path) end

-- The board, found when a command first needs it.
local BOARD
local function kind()
  if not BOARD then
    local k, why = board.find(opts.board)
    if not k then error(why, 0) end
    BOARD = k
  end
  return BOARD
end
local function open() return board.open(kind(), { clock_div = opts['clock-div'], index = opts.index }) end

-- Runs fn(dev) and always closes the cable.
local function with_board(fn)
  local dev = open()
  local ok, err = pcall(fn, dev)
  dev:close()
  if not ok then error(err, 0) end
end

-- The name of a design's bitstream on the board in use: npu, npu_bnn, ... or fomu_npu, ...
local function NAME(design) return npu.bitstream(design, kind()) end

-- The registers and the design name, or nil and the reason if no Orrery bitstream answers.
local function identify(dev)
  local regs, why = link.identify(dev)
  if not regs then return nil, why end
  return regs, link.design(regs.CAPS)
end

-- ---------------- reports ----------------
local function report_run(r)
  local what = ({ single = 'one image per run', dual = 'dual 8x8, two images per run',
                  acc16 = 'dual 8x8 with 16-bit accumulators', stream = 'streaming' })[r.variant]
  printf('%s, %s: %d images, %d correct = %.2f %%', NAME(r.design), what, r.n, r.correct, 100 * r.correct / r.n)
  printf('  identical to the Lua predictions: %d of %d', r.agree, r.n)
  printf('  on-chip clocks: %d in total, %.1f per image (%.1f us at 24 MHz)', r.cycles, r.cycles / r.n, r.cycles / r.n / 24)
  if r.eng_busy and r.eng_busy > 0 then
    printf('  engines busy in %.1f %% of those clocks; processing elements given operands in %.1f %% of the engine clocks',
           100 * r.eng_busy / r.cycles, 100 * r.eng_issue / r.eng_busy)
  end
  printf('  wall clock with the link: %.1f s, %.0f images per second', r.seconds, r.n / r.seconds)
end

-- ---------------- commands ----------------
local commands = {}

function commands.list()
  local ok, all = pcall(ftdi.list)
  if not ok then printf('FTDI: %s', tostring(all)) all = {} end
  for _, d in ipairs(all) do
    printf('index %d: %s%s', d.index, d.description ~= '' and d.description or '(no description)',
           d.in_use and '  (in use by another program)' or string.format('  type %d, id %08X', d.type, d.id))
  end
  local fomu, dfu = require 'orrery.fomu', require 'orrery.dfu'
  local dev = fomu.open()
  if dev then printf('Fomu with an Orrery design, on %s', dev.name); dev:close() end
  if dfu.present() then printf('Fomu in its boot loader, Foboot') end
end

function commands.id()
  with_board(function(dev)
    local regs, design = identify(dev)
    if not regs then printf('no Orrery bitstream answers: %s', tostring(design)) return end
    printf('Orrery on a %s, contract version %d.%d, design %s', board.title[kind()], regs.VERSION.major, regs.VERSION.minor,
           design and NAME(design) or 'unknown')
  end)
end

function commands.status()
  with_board(function(dev)
    local r, design = identify(dev)
    if not r then error('no Orrery bitstream answers: ' .. tostring(design), 0) end
    local caps, e = r.CAPS, {}
    for _, k in ipairs{ 'matvec', 'conv', 'bnn', 'lutnet', 'dual', 'stage', 'boot' } do if caps[k] then e[#e + 1] = k end end
    printf('board             %s', board.title[kind()])
    printf('design            %s, contract version %d.%d', design and NAME(design) or 'unknown', r.VERSION.major, r.VERSION.minor)
    printf('contains          %s; %d processing elements, %d-bit accumulators', table.concat(e, ', '), caps.pes, caps.pes > 0 and caps.acc_bits + 1 or 0)
    printf('boot              %s; self test %d of %d',
           ({ [0] = 'loading', 'model loaded from flash', 'no usable model in flash', 'no boot loader' })[r.STATUS.boot], r.SELFTEST.passed, r.SELFTEST.total)
    printf('state             %s%s; last error %s', r.STATUS.running and 'a program is running' or 'idle', r.STATUS.queued and ', one RUN queued' or '',
           link.ERR_NAME[r.STATUS.error] or tostring(r.STATUS.error))
    printf('last program      RESULT 0x%08X, %d clocks', r.RESULT, r.CYCLES)
    printf('programs run      %d', r.RUNS)
    printf('uptime            %d clocks', r.UPTIME)
    printf('sequencer busy    %d clocks', r.SEQ_BUSY)
    printf('engines busy      %d clocks, of which %d gave the PEs operands (%.1f %%)', r.ENG_BUSY, r.ENG_ISSUE, r.ENG_BUSY > 0 and 100 * r.ENG_ISSUE / r.ENG_BUSY or 0)
    printf('link              %d bytes received, %d sent; %d frames accepted, %d refused', r.LINK_RX, r.LINK_TX, r.LINK_FRAMES.frames, r.LINK_FRAMES.errors)
  end)
end

function commands.echo()
  local n = tonumber(words[1]) or 255
  with_board(function(dev)
    local t = {}
    for i = 1, n do t[i] = string.char(math.random(0, 255)) end
    local payload = table.concat(t)
    local body = link.expect(dev:spi(link.frame(link.CMD.ECHO, payload, n + 16)), 1, link.CMD.ECHO, 'ECHO')
    if body ~= payload then error('the echo differs from what was sent', 0) end
    printf('echo of %d bytes: correct', n)
  end)
end

function commands.bench()
  local frames = tonumber(words[1]) or 200
  with_board(function(dev)
    math.randomseed(1234)
    local payloads, t = {}, {}
    for k = 1, frames do
      local p = {}
      for i = 1, 255 do p[i] = string.char(math.random(0, 255)) end
      payloads[k] = table.concat(p); t[k] = link.frame(link.CMD.ECHO, payloads[k], k == frames and 16 or 0)
    end
    local tx = table.concat(t)
    local t0 = ftdi.now_ms()
    local rx = dev:spi(tx)
    local sec = (ftdi.now_ms() - t0) / 1000
    local pos, bad = 1, 0
    for k = 1, frames do
      local body, nxt = link.expect(rx, pos, link.CMD.ECHO, 'ECHO frame ' .. k)
      if body ~= payloads[k] then bad = bad + 1 end
      pos = nxt
    end
    printf('%d frames of 255 bytes: %d bytes on the wire in %.3f s = %.0f KB/s on the wire, %.0f KB/s of payload; %s; %d mismatches',
           frames, #tx, sec, #tx / sec / 1024, frames * 255 / sec / 1024,
           dev.board == 'fomu' and 'USB serial port' or string.format('SPI clock %.1f MHz', dev:sck_hz() / 1e6), bad)
    if bad > 0 then error('link errors', 0) end
  end)
end

function commands.memtest()
  with_board(function(dev)
    math.randomseed(2026)
    local fail = false
    for _, m in ipairs{ { 'WEIGHTS', 'weights', 131072 }, { 'ACT_A', 'activation buffer A', 2048 }, { 'ACT_B', 'activation buffer B', 2048 } } do
      local t = {}
      for i = 1, m[3] do t[i] = string.char(math.random(0, 255)) end
      local data = table.concat(t)
      local t0 = ftdi.now_ms(); link.write(dev, m[1], 0, data); local tw = (ftdi.now_ms() - t0) / 1000
      t0 = ftdi.now_ms(); local back = link.read(dev, m[1], 0, m[3]); local tr = (ftdi.now_ms() - t0) / 1000
      local bad = 0
      if back ~= data then for i = 1, m[3] do if back:byte(i) ~= data:byte(i) then bad = bad + 1 end end end
      printf('%-20s %7d bytes  write %.3f s (%.0f KB/s)  read %.3f s (%.0f KB/s)  mismatches: %d', m[2], m[3], tw, m[3] / tw / 1024, tr, m[3] / tr / 1024, bad)
      if bad > 0 then fail = true end
    end
    if fail then error('memory test failed', 0) end
    printf('note: the weight memory now holds test data; reload the model (run without --no-load, or power-cycle the default design)')
  end)
end

-- A .bin file, or a bitstream name. On a Fomu, the UPduino's names stand for the Fomu's
-- bitstreams of the same designs: "npu_bnn" is fomu_bnn.
local function bitstream_path(name)
  if name:match('%.bin$') then return name end
  for d, info in pairs(npu.designs) do
    if name == info.bitstream then name = NAME(d) end
  end
  return root .. '/bitstreams/' .. name .. '.bin'
end

function commands.program()
  local target = words[1] or error('program: name a design (npu, npu_bnn, npu_cnn, lutnet) or a .bin file', 0)
  local path = bitstream_path(target)
  local data = slurp(path)
  printf('writing %s (%d bytes) to the %s', path, #data, board.title[kind()])
  local sec = board.program(kind(), data, function(s) printf('  %s', s) end, { index = opts.index })
  printf('done in %.1f s', sec)
end

-- The boot loader checks the image when the FPGA configures next: magic, contract version and
-- the accumulator width the model needs. `status` then shows whether the model was accepted.
commands['flash-model'] = function()
  if kind() ~= 'upduino' then error('flash-model: only a UPduino loads a model from its flash', 0) end
  local data = slurp(root .. '/model/mlp/flash_model.bin')
  printf('writing the INT8 model (%d bytes) at flash address 0x%06X', #data, flash.MODEL_OFFSET)
  local r = flash.write(data, flash.MODEL_OFFSET, { log = function(s) printf('  %s', s) end, index = opts.index })
  printf('done in %.1f s', r.seconds)
end

function commands.run()
  with_board(function(dev)
    local regs, design = identify(dev)
    if not regs or not design then error('no Orrery bitstream answers: program a design first', 0) end
    local variant = opts.dual and 'dual' or opts.acc16 and 'acc16' or opts.stream and 'stream' or 'single'
    if variant ~= 'single' and design ~= 'int8' then error('--dual, --acc16 and --stream need the INT8 design (npu)', 0) end
    local r = npu.classify(dev, root, design, { n = opts.images, variant = variant, load = not opts['no-load'],
      progress = function(done, correct) printf('  %5d images, %.2f %% correct so far', done, 100 * correct / done) end })
    report_run(r)
    if r.agree ~= r.n then error('the board and the Lua model disagree', 0) end
  end)
end

function commands.layers()
  with_board(function(dev)
    local regs, design = identify(dev)
    if not regs or not design then error('no Orrery bitstream answers: program a design first', 0) end
    local r = npu.check_layers(dev, root, design, { n = opts.images, load = not opts['no-load'] })
    printf('%s, layer by layer: %d images, %d values compared with the reference model in %.1f s', NAME(design), r.n, r.values, r.seconds)
    for _, L in ipairs(r.layers) do printf('  %-16s %8d values, %d differ', L.what, L.values, L.mismatches) end
    if r.mismatches > 0 then error('the board and the reference model disagree: ' .. r.first, 0) end
  end)
end

function commands.im2col()
  with_board(function(dev)
    local _, design = identify(dev)
    if design ~= 'cnn' then error('this experiment needs the CNN design: luajit host/cli.lua program npu_cnn', 0) end
    local r = npu.im2col_experiment(dev, root)
    printf('conv engine:        %d clocks for %d output positions (%.2f per position)', r.conv_clocks, r.positions, r.conv_clocks / r.positions)
    printf('im2col on MATVEC:   %d clocks for one 3x3 window, so %d clocks for the layer: %.2f times the conv engine',
           r.patch_clocks, r.im2col_clocks, r.ratio)
    printf('weight rows read:   %d by the conv engine, %d by im2col', r.weight_reads_conv, r.weight_reads_im2col)
    printf('im2col copy:        %d bytes, in buffers of 2,048 bytes', r.copy_bytes)
    if opts.record then
      local f = assert(io.open(opts.record, 'w'))
      f:write('-- The conv layer of the CNN two ways, measured on the board by: luajit host/cli.lua im2col --record ', opts.record, '\n')
      f:write('-- conv_clocks: engine clocks of the layer on the conv engine. patch_clocks: engine clocks of one 3x3\n')
      f:write('-- window as a 9-input layer on the MATVEC engine. The other figures are derived from these two.\n')
      f:write(string.format('return {\n  date = %q,\n  positions = %d,\n  conv_clocks = %d,\n  patch_clocks = %d,\n  im2col_clocks = %d,\n', os.date('%Y-%m-%d'),
        r.positions, r.conv_clocks, r.patch_clocks, r.im2col_clocks))
      f:write(string.format('  weight_reads_conv = %d,\n  weight_reads_im2col = %d,\n  copy_bytes = %d,\n}\n', r.weight_reads_conv, r.weight_reads_im2col, r.copy_bytes))
      f:close()
      printf('recorded in %s', opts.record)
    end
  end)
end

-- Writes each design to the board and checks it against the Lua model, image for image. The INT8
-- design is last, so a UPduino ends on the default design with its model in flash. A Fomu has no
-- model in flash: every design gets its model over the link.
-- With --record FILE the measurements are also written as a Lua table, which tools/results.lua
-- reads. No number of the results table is typed by hand.
commands['board-test'] = function()
  local n = opts.images or 10000
  local set = mnist.test_set(root)
  local rows, fails, t0 = 0, 0, ftdi.now_ms()
  local rec = { runs = {}, layers = {} }
  local function row(ok, what, detail)
    rows = rows + 1
    if not ok then fails = fails + 1 end
    printf('  %-4s %-36s %s', ok and 'ok' or 'FAIL', what, detail or '')
  end
  local function run(design, what, o)
    local ok, r = pcall(function()
      local res
      with_board(function(dev)
        o.set = set; o.n = n
        if dev.board == 'upduino' then rec.sck_mhz = dev:sck_hz() / 1e6 end
        res = npu.classify(dev, root, design, o)
      end)
      return res
    end)
    if not ok then row(false, what, tostring(r)) return end
    row(r.agree == r.n and r.n > 0, what, string.format('%d of %d identical to Lua, %.2f %% correct, %.1f clocks per image, %.0f images/s',
        r.agree, r.n, 100 * r.correct / r.n, r.cycles / r.n, r.n / r.seconds))
    rec.runs[#rec.runs + 1] = { design = NAME(design), variant = o.variant or 'single', images = r.n, identical = r.agree,
                                correct = r.correct, clocks = r.cycles, seconds = r.seconds,
                                eng_busy = r.eng_busy or 0, eng_issue = r.eng_issue or 0 }
  end
  local function layers(design, o)
    local ok, r = pcall(function()
      local res
      with_board(function(dev) o.set = set; o.n = math.min(n, opts.layers or 200); res = npu.check_layers(dev, root, design, o) end)
      return res
    end)
    if not ok then row(false, 'every layer against the reference', tostring(r)) return end
    row(r.mismatches == 0 and r.values > 0, 'every layer against the reference',
        string.format('%d images, %d values, %d differ%s', r.n, r.values, r.mismatches, r.first and (' (' .. r.first .. ')') or ''))
    rec.layers[#rec.layers + 1] = { design = NAME(design), images = r.n, values = r.values, differ = r.mismatches }
  end
  local function led()
    local ok, res, seen = pcall(function() local a, b; with_board(function(dev) a, b = npu.led_check(dev) end); return a, b end)
    row(ok and res, 'activity light: working, ready, idle', ok and table.concat(seen or {}, ', ') or tostring(res))
  end
  local order = { 'bnn', 'cnn', 'lutnet', 'int8' }
  if opts.only then
    order = {}
    for design, info in pairs(npu.designs) do if opts.only == info.bitstream or opts.only == NAME(design) then order = { design } end end
    if #order == 0 then error('--only: name one of npu, npu_bnn, npu_cnn, lutnet', 0) end
  end
  local fomu = kind() == 'fomu'
  printf('board: %s', board.title[kind()])
  for _, design in ipairs(order) do
    printf('== %s (%s)', NAME(design), npu.designs[design].title)
    local data = slurp(bitstream_path(NAME(design)))
    local ok, r = pcall(board.program, kind(), data, nil, { index = opts.index })
    row(ok, fomu and 'load bitstream through Foboot' or 'write bitstream (verified)', ok and (#data .. ' bytes') or tostring(r))
    if ok then
      if design == 'int8' and fomu then
        run(design, 'one image per run', {})
        run(design, 'dual 8x8, two images per run', { load = false, variant = 'dual' })
        run(design, '16-bit accumulators', { load = false, variant = 'acc16' })
        run(design, 'streaming', { load = false, variant = 'stream' })
        layers(design, { load = false })
      elseif design == 'int8' then
        local model = slurp(root .. '/model/mlp/flash_model.bin')
        local ok2, r2 = pcall(flash.write, model, flash.MODEL_OFFSET, { index = opts.index })
        row(ok2, 'write model to flash (verified)', ok2 and (#model .. ' bytes') or tostring(r2))
        ftdi.sleep(500)
        local okb, c = pcall(function() local c; with_board(function(dev) c = link.regs(dev) end); return c end)
        row(okb and c.STATUS.boot == 1 and c.SELFTEST.total > 0 and c.SELFTEST.passed == c.SELFTEST.total, 'boot from flash and self test',
            okb and string.format('status %d, %d of %d', c.STATUS.boot, c.SELFTEST.passed, c.SELFTEST.total) or tostring(c))
        run(design, 'one image per run (flash model)', { load = false })
        run(design, 'dual 8x8, two images per run', { load = false, variant = 'dual' })
        run(design, '16-bit accumulators', { load = false, variant = 'acc16' })
        run(design, 'streaming', { load = false, variant = 'stream' })
        layers(design, { load = false })
      else
        ftdi.sleep(300)
        run(design, 'classify the test set', {})
        if design ~= 'lutnet' then layers(design, { load = false }) end
      end
      led()
    end
  end
  printf('')
  printf('%d of %d checks passed in %.1f min', rows - fails, rows, (ftdi.now_ms() - t0) / 60000)
  if opts.record then
    local f = assert(io.open(opts.record, 'w'))
    f:write('-- Board measurements, written by: luajit host/cli.lua board-test --record ', opts.record, '\n')
    f:write('-- clocks: on-chip clock count summed over the images; seconds: wall time on the PC, link included.\n')
    f:write('-- eng_busy: clocks with an engine running; eng_issue: clocks in which the processing elements were given\n')
    f:write('-- operands (both from the chip\'s counters; 0 where a design has no such counter). sck_mhz: the SPI clock\n')
    f:write('-- of a UPduino (a Fomu links through USB).\n')
    f:write(string.format('return {\n  date = %q,\n  board = %q,\n', os.date('%Y-%m-%d'), kind()))
    if rec.sck_mhz then f:write(string.format('  sck_mhz = %.1f,\n', rec.sck_mhz)) end
    f:write(string.format('  checks = { passed = %d, total = %d },\n  runs = {\n', rows - fails, rows))
    for _, r in ipairs(rec.runs) do
      f:write(string.format('    { design = %q, variant = %q, images = %d, identical = %d, correct = %d, clocks = %d, seconds = %.3f, eng_busy = %d, eng_issue = %d },\n',
        r.design, r.variant, r.images, r.identical, r.correct, r.clocks, r.seconds, r.eng_busy, r.eng_issue))
    end
    f:write('  },\n  layers = {\n')
    for _, r in ipairs(rec.layers) do
      f:write(string.format('    { design = %q, images = %d, values = %d, differ = %d },\n', r.design, r.images, r.values, r.differ))
    end
    f:write('  },\n}\n')
    f:close()
    printf('recorded in %s', opts.record)
  end
  if fails > 0 then error('board test failed', 0) end
end

-- Runs the plain-Lua reference models over the test set and compares them with the golden
-- predictions written by the Torch exporters. Needs no board.
commands['check-models'] = function()
  local ref = require 'orrery.refmodel'
  local set = mnist.test_set(root)
  local n = math.min(opts.images or set.n, set.n)
  local fails = 0
  local function check(design, what, golden_file, arg2, board_kind)
    local dir = root .. '/' .. npu.model(design, board_kind)
    local model, golden = ref.load(design, dir), npu.read_predictions(dir .. '/golden/' .. golden_file)
    local agree, correct, t0 = 0, 0, ftdi.now_ms()
    for i = 0, n - 1 do
      local d = model:predict(set.pixels + 784 * i, arg2)
      if d == golden[i + 1] then agree = agree + 1 end
      if d == set.label(i) then correct = correct + 1 end
    end
    if agree ~= n then fails = fails + 1 end
    printf('  %-4s %-34s %d of %d identical to the golden file, %.2f %% correct, %.1f s',
           agree == n and 'ok' or 'FAIL', what, agree, n, 100 * correct / n, (ftdi.now_ms() - t0) / 1000)
  end
  check('int8',   'INT8 MLP',                       'pred_all.txt')
  check('int8',   'INT8 MLP, 16-bit accumulators',  'pred_acc16_all.txt', true)
  check('cnn',    'CNN',                            'pred_all.txt')
  check('bnn',    'binarized MLP',                  'pred_all.txt')
  check('lutnet', 'LUT network',                    'pred_all.txt')
  check('lutnet', 'LUT network of the Fomu',        'pred_all.txt', nil, 'fomu')
  if fails > 0 then error('a reference model disagrees with its golden file', 0) end
end

-- ---------------- main ----------------
local fn = commands[command or '']
if not fn then
  io.write('usage: luajit host/cli.lua <command> [options]\ncommands: list, id, status, echo, bench, memtest, program, flash-model, run, layers, board-test, check-models, im2col\n',
           'see the top of host/cli.lua for the options\n')
  os.exit(command and 1 or 0)
end
local ok, err = pcall(fn)
if not ok then io.stderr:write('error: ', tostring(err), '\n'); os.exit(1) end
