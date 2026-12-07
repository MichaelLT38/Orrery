-- NPU client: prepares inputs, loads models, runs images and checks layers on any of the four
-- designs, over the version 2 link (orrery.link).
local ffi   = require 'ffi'
local bit   = require 'bit'
local link  = require 'orrery.link'
local ftdi  = require 'orrery.ftdi'
local mnist = require 'orrery.mnist'
local spec  = link.spec
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

local M = {}

-- design name -> bitstream file and model folder on the UPduino, and the same on the Fomu. The
-- Fomu's LUT network is a smaller one: the UPduino's does not fit beside the Fomu's USB core.
M.designs = {
  int8   = { bitstream = 'npu',     model = 'model/mlp',          fomu = 'fomu_npu',    title = 'INT8 MLP on 8 multiply-accumulate lanes' },
  bnn    = { bitstream = 'npu_bnn', model = 'model/bnn',          fomu = 'fomu_bnn',    title = 'binarized MLP, XNOR and popcount' },
  cnn    = { bitstream = 'npu_cnn', model = 'model/cnn',          fomu = 'fomu_cnn',    title = 'CNN, systolic 3x3 convolution' },
  lutnet = { bitstream = 'lutnet',  model = 'model/lutnet_local', fomu = 'fomu_lutnet', fomu_model = 'model/lutnet_fomu',
             title = 'LUT network' },
}
M.order = { 'int8', 'bnn', 'cnn', 'lutnet' }

-- The bitstream (a name in bitstreams/) and the model folder of a design on a board, 'upduino'
-- (the default) or 'fomu'. dev.board names the board of an open device.
function M.bitstream(design, board)
  local d = M.designs[design]
  return board == 'fomu' and d.fomu or d.bitstream
end
function M.model(design, board)
  local d = M.designs[design]
  return board == 'fomu' and d.fomu_model or d.model
end

local function slurp(path)
  local f = assert(io.open(path, 'rb'), 'cannot read ' .. path)
  local s = f:read('*a'); f:close()
  return s
end
M.slurp = slurp

-- manifest.txt: one "key = value" per line; numbers become numbers
function M.read_manifest(dir)
  local m = {}
  for line in slurp(dir .. '/manifest.txt'):gmatch('[^\r\n]+') do
    local k, v = line:match('^%s*([^=#]-)%s*=%s*(.-)%s*$')
    if k then m[k] = tonumber(v) or v end
  end
  return m
end

-- a golden prediction file: one digit per line; returns an array (image i is entry i + 1)
function M.read_predictions(path)
  local t = {}
  for v in slurp(path):gmatch('%d+') do t[#t + 1] = tonumber(v) end
  return t
end

-- ---------------- inputs ----------------
-- INT8 designs take pixel >> 1 (0..127). Binary designs take one bit per pixel (pixel >= 128),
-- bit j in byte j / 8 at position j % 8.
local function shr1(pixels, i)
  local src, buf = pixels + 784 * i, ffi.new('uint8_t[784]')
  for k = 0, 783 do buf[k] = rshift(src[k], 1) end
  return ffi.string(buf, 784)
end

local function pack_bits(pixels, i, n_bytes, pad_ones)
  local src, buf = pixels + 784 * i, ffi.new('uint8_t[?]', n_bytes)
  for j = 0, 8 * n_bytes - 1 do
    local one = pad_ones
    if j < 784 then one = src[j] >= 128 end
    if one then buf[rshift(j, 3)] = bor(buf[rshift(j, 3)], lshift(1, band(j, 7))) end
  end
  return ffi.string(buf, n_bytes)
end

-- The LUT network takes only the rectangle of the image that it reads (manifest: in_row0,
-- in_col0, in_rows, in_cols), row by row, one bit per pixel.
local function pack_rectangle(pixels, i, man)
  local src, n_bytes = pixels + 784 * i, man.in_rows * man.in_cols / 8
  local buf = ffi.new('uint8_t[?]', n_bytes)
  for r = 0, man.in_rows - 1 do
    for c = 0, man.in_cols - 1 do
      if src[(man.in_row0 + r) * 28 + man.in_col0 + c] >= 128 then
        local j = r * man.in_cols + c
        buf[rshift(j, 3)] = bor(buf[rshift(j, 3)], lshift(1, band(j, 7)))
      end
    end
  end
  return ffi.string(buf, n_bytes)
end

-- region and bytes for image i of the test set
function M.input(set, i, design, man)
  if design == 'bnn' then return 'BITS', pack_bits(set.pixels, i, 8 * man.rows1, true) end
  if design == 'lutnet' then return 'BITS', pack_rectangle(set.pixels, i, man) end
  return 'ACT_A', shr1(set.pixels, i)
end

-- ---------------- model ----------------
-- Refuses a model whose sums can need more bits than the chip's accumulators have. The exporter
-- proves the number and writes it to the manifest (acc_bits); the chip reports its width in CAPS.
function M.check_acc_bits(man, caps)
  local chip = caps.acc_bits + 1
  if man.acc_bits and man.acc_bits > chip then
    error(string.format('this model needs %d-bit accumulators and the chip has %d bits', man.acc_bits, chip), 0)
  end
end

function M.load_model(dev, design, dir, man, caps)
  local parts
  if design == 'int8' or design == 'cnn' then
    M.check_acc_bits(man, caps or link.regs(dev).CAPS)
    parts = { { 'WEIGHTS', 0, 'weights.bin' }, { 'PARAMS', 0, 'params.bin' }, { 'PROGRAM', 0, 'program.bin' } }
  elseif design == 'bnn' then
    parts = { { 'WEIGHTS', 8 * man.w_base, 'weights.bin' }, { 'PARAMS', 4 * man.thr_base1, 'thresholds.bin' },
              { 'PROGRAM', 16 * man.pc, 'program.bin' } }
  else
    return 0                                           -- the LUT network has no model to load
  end
  local bytes = 0
  for _, p in ipairs(parts) do
    local data = slurp(dir .. '/' .. p[3])
    link.write(dev, p[1], p[2], data)
    bytes = bytes + #data
  end
  return bytes
end

-- Start pc and an upper estimate of the run time in clocks.
function M.run_plan(design, man, variant)
  local dual = design == 'int8' and (variant == 'dual' or variant == 'acc16')
  local est, pc
  if design == 'int8' then
    est = man.l1_groups * (784 + 40) + man.l2_groups * (64 + 40) + 300
    pc = 0
    if dual then pc = (variant == 'acc16') and man.acc16_pc or man.dual_pc; est = est + 600 end
  elseif design == 'cnn' then est, pc = 10500, 0
  elseif design == 'bnn' then est, pc = man.n_hidden * man.rows1 + 240, man.pc
  else est, pc = 64, 0 end
  return { pc = pc, est = est, dual = dual }
end

-- Streaming (INT8 design with input staging): image k goes to staging bank k % 2 and a RUN on
-- that bank follows at once. A RUN is answered when its program halts, so the next image travels
-- while the present one is computed, and a RUN that arrives early waits in the chip's queue.
local function stream(dev, set, start, n, man, plan, digits)
  local cycles, tail = 0, string.rep('\0', link.filler_for(plan.est, dev:sck_hz()) + 32)
  for b0 = 0, n - 1, 24 do
    local nb, t = math.min(24, n - b0), {}
    for j = 0, nb - 1 do
      local bank = (b0 + j) % 2
      local _, data = M.input(set, start + b0 + j, 'int8', man)
      t[#t + 1] = table.concat(link.write_frames('STAGE', 1024 * bank, data))
      t[#t + 1] = link.run_frame(man.stream_pc, bank)
    end
    t[#t + 1] = tail                                       -- time for the last reply
    local rx, pos, got = dev:spi(table.concat(t)), 1, 0
    while got < nb do
      local cmd, body, nxt, ok = link.next_reply(rx, pos)
      if not cmd or not ok then error('streaming: a reply is missing or damaged at image ' .. (start + b0 + got), 0) end
      pos = nxt
      if cmd == link.CMD.RUN then
        digits[#digits + 1] = link.u32le(body, 1); cycles = cycles + link.u32le(body, 5); got = got + 1
      elseif cmd ~= link.CMD.WRITE then
        error(string.format('streaming: unexpected reply 0x%02X (%s)', cmd, cmd == link.CMD.ERR and link.ERR_NAME[body:byte(1)] or ''), 0)
      end
    end
  end
  return cycles
end

-- Runs images start .. start + n - 1. Returns the digits (array) and the summed on-chip clock count.
function M.runs(dev, set, start, n, design, man, variant)
  local plan, digits, cycles = M.run_plan(design, man, variant), {}, 0
  if design == 'int8' and variant == 'stream' then return digits, stream(dev, set, start, n, man, plan, digits) end
  local step = plan.dual and 2 or 1
  local wait = string.rep('\0', link.filler_for(plan.est, dev:sck_hz()) + 12)
  for b0 = 0, n - 1, 24 do                       -- 24 images per USB transfer
    local nb, t, acks = math.min(24, n - b0), {}, {}
    for j = 0, nb - 1, step do
      local ack = 0
      for h = 0, step - 1 do                     -- dual: the second image goes to buffer B
        local region, data = M.input(set, start + b0 + j + h, design, man)
        if h == 1 then region = 'ACT_B' end
        local frames = link.write_frames(region, 0, data)
        t[#t + 1] = table.concat(frames); ack = ack + #frames
      end
      acks[#acks + 1] = ack
      t[#t + 1] = link.run_frame(plan.pc, 0) .. wait
    end
    local rx, pos = dev:spi(table.concat(t)), 1
    for q = 1, #acks do
      for _ = 1, acks[q] do local _, nxt = link.expect(rx, pos, link.CMD.WRITE, 'an input write'); pos = nxt end
      local body, nxt = link.expect(rx, pos, link.CMD.RUN, 'RUN')
      pos = nxt
      local res = link.u32le(body, 1)
      cycles = cycles + link.u32le(body, 5)
      if plan.dual then digits[#digits + 1] = rshift(res, 16); digits[#digits + 1] = band(res, 0xFFFF)
      else digits[#digits + 1] = res end
    end
  end
  return digits, cycles
end

-- Classifies the first n test images on the board and compares with the Lua model's predictions.
--   opt.n         images (default: all)
--   opt.variant   'single' (default), 'dual', 'acc16' or 'stream' (INT8 design only)
--   opt.load      false = use the model already in the chip (booted from flash)
--   opt.set       MNIST test set, if already loaded
--   opt.progress  function(done, correct) called every 1,000 images
function M.classify(dev, root, design, opt)
  opt = opt or {}
  assert(M.designs[design], 'unknown design ' .. tostring(design))
  local dir = root .. '/' .. M.model(design, dev.board)
  local man = M.read_manifest(dir)
  local variant = opt.variant or 'single'
  local golden = M.read_predictions(dir .. '/golden/' .. (variant == 'acc16' and 'pred_acc16_all.txt' or 'pred_all.txt'))
  local set = opt.set or mnist.test_set(root)
  local n = math.min(opt.n or set.n, set.n)
  if variant == 'dual' or variant == 'acc16' then n = n - n % 2 end
  local loaded
  if opt.load ~= false then loaded = M.load_model(dev, design, dir, man) end

  local res = { design = design, variant = variant, n = n, correct = 0, agree = 0, cycles = 0, bad = 0, digits = {}, man = man, loaded = loaded }
  -- the chip's own counters, before and after: clocks with an engine running, and clocks in
  -- which the processing elements were given operands (the LUT network has no such counters)
  local before = design ~= 'lutnet' and link.regs(dev) or nil
  local t0 = ftdi.now_ms()
  for b0 = 0, n - 1, 1000 do
    local nb = math.min(1000, n - b0)
    local digits, cycles = M.runs(dev, set, b0, nb, design, man, variant)
    res.cycles = res.cycles + cycles
    for k = 1, nb do
      local i, d = b0 + k - 1, digits[k]
      res.digits[i + 1] = d
      if d > 9 then res.bad = res.bad + 1 end
      if d == set.label(i) then res.correct = res.correct + 1 end
      if d == golden[i + 1] then res.agree = res.agree + 1 end
    end
    if opt.progress then opt.progress(b0 + nb, res.correct) end
  end
  res.seconds = (ftdi.now_ms() - t0) / 1000
  res.runs = (variant == 'dual' or variant == 'acc16') and n / 2 or n
  if before then
    local after = link.regs(dev)
    res.seq_busy  = (after.SEQ_BUSY - before.SEQ_BUSY) % 2 ^ 32
    res.eng_busy  = (after.ENG_BUSY - before.ENG_BUSY) % 2 ^ 32
    res.eng_issue = (after.ENG_ISSUE - before.ENG_ISSUE) % 2 ^ 32
  end
  return res
end

-- ---------------- per-layer check ----------------
-- What each instruction of a model's program leaves in the chip's memories, and the field of the
-- reference model (orrery.refmodel) that holds the same values after predict().
--   out    bytes in an activation buffer (INT8) or in the bit buffers
--   trace  32-bit words in the trace memory: the sums of an INT8 layer, the scores of the BNN
-- A count is a number, a key of the manifest, or a function of the manifest.
local LAYERS = {
  int8 = {
    { what = 'layer 1',         out = { region = 'ACT_B', n = 'l1_n_out', ref = 'h' },      trace = { n = 'l1_n_out', ref = 'sum1' } },
    { what = 'layer 2',         out = { region = 'ACT_A', n = 'l2_n_out', ref = 'logits' }, trace = { n = 'l2_n_out', ref = 'sum2' } },
  },
  cnn = {
    { what = 'conv and pool',   out = { region = 'ACT_B', n = 'pooled', ref = 'h' } },
    { what = 'fully connected', out = { region = 'ACT_A', n = 10, ref = 'logits' },         trace = { n = 10, ref = 'sum2' } },
  },
  bnn = {     -- the hidden bits are in bit buffer 1, which starts at byte 128 of the BITS region
    { what = 'hidden layer',    out = { region = 'BITS', offset = 128, n = function(man) return 8 * man.rows2 end, ref = 'hb', unsigned = true } },
    { what = 'output layer',    trace = { n = 'n_out', ref = 'scores' } },
  },
}

-- Runs images layer by layer and compares every value with the reference model.
-- Each layer is run as its own program: the layer's instruction, taken from the model's
-- program, followed by HALT. The programs go into the last four program slots.
--   opt.n      images (default 100)      opt.set    MNIST test set, if already loaded
--   opt.load   false = use the model already in the chip
-- Returns { n, values, mismatches, layers = { { what, values, mismatches } }, first = text or nil }.
function M.check_layers(dev, root, design, opt)
  opt = opt or {}
  local steps = LAYERS[design] or error('there is no per-layer check for design ' .. tostring(design), 0)
  local dir = root .. '/' .. M.model(design, dev.board)
  local man = M.read_manifest(dir)
  local ref = require('orrery.refmodel').load(design, dir)
  local set = opt.set or mnist.test_set(root)
  local n = math.min(opt.n or 100, set.n)
  if opt.load ~= false then M.load_model(dev, design, dir, man) end
  local function count(v) return type(v) == 'function' and v(man) or (type(v) == 'string' and man[v]) or v end

  local prog, HALT, t = slurp(dir .. '/program.bin'), spec.assemble('HALT'), {}
  for k = 1, #steps do t[k] = prog:sub(16 * k - 15, 16 * k) .. HALT end
  local PC0 = 32 - 2 * #steps
  link.write(dev, 'PROGRAM', 16 * PC0, table.concat(t))

  local wait = string.rep('\0', link.filler_for(M.run_plan(design, man).est, dev:sck_hz()) + 12)
  local res = { n = n, values = 0, mismatches = 0, layers = {} }
  for k, s in ipairs(steps) do res.layers[k] = { what = s.what, values = 0, mismatches = 0 } end
  local t0 = ftdi.now_ms()
  for i = 0, n - 1 do
    ref:predict(set.pixels + 784 * i)
    -- one transfer per image: the input, then for each layer its run and the reads of what it wrote
    local region, data = M.input(set, i, design, man)
    local frames = link.write_frames(region, 0, data)
    local tx, reads = { table.concat(frames) }, {}
    for k, s in ipairs(steps) do
      tx[#tx + 1] = link.run_frame(PC0 + 2 * (k - 1), 0) .. wait
      local function queue(kind, sp, reg, offset, bytes)
        local r = { layer = k, kind = kind, spec = sp, chunks = {} }
        for o = 0, bytes - 1, 255 do
          local nb = math.min(255, bytes - o)
          tx[#tx + 1] = link.read_frame(reg, offset + o, nb); r.chunks[#r.chunks + 1] = nb
        end
        reads[#reads + 1] = r
      end
      if s.out   then queue('out', s.out, s.out.region, s.out.offset or 0, count(s.out.n)) end
      if s.trace then queue('trace', s.trace, 'TRACE', 0, 4 * count(s.trace.n)) end
    end
    local rx = dev:spi(table.concat(tx))
    local pos, at = 1, 1
    for _ = 1, #frames do local _, nxt = link.expect(rx, pos, link.CMD.WRITE, 'an input write'); pos = nxt end
    for k = 1, #steps do
      local _, nxt = link.expect(rx, pos, link.CMD.RUN, 'the RUN of ' .. steps[k].what)
      pos = nxt
      while reads[at] and reads[at].layer == k do
        local r, parts = reads[at], {}
        for _, nb in ipairs(r.chunks) do
          local body, nx = link.expect(rx, pos, link.CMD.READ, 'a read after ' .. steps[k].what)
          if #body ~= nb then error('a read returned ' .. #body .. ' bytes, expected ' .. nb, 0) end
          parts[#parts + 1] = body; pos = nx
        end
        local got, want, L = table.concat(parts), ref[r.spec.ref], res.layers[k]
        local nv = (r.kind == 'trace') and #got / 4 or #got
        for j = 0, nv - 1 do
          local v
          if r.kind == 'trace' then v = link.i32le(got, 4 * j + 1)
          elseif r.spec.unsigned then v = got:byte(j + 1)
          else v = link.i8(got:byte(j + 1)) end
          L.values = L.values + 1
          if v ~= want[j] then
            L.mismatches = L.mismatches + 1
            res.first = res.first or string.format('image %d, %s, %s[%d]: chip %d, reference %d', i, steps[k].what,
              r.kind == 'trace' and 'trace' or 'output', j, v, want[j])
          end
        end
        at = at + 1
      end
    end
  end
  for _, L in ipairs(res.layers) do res.values = res.values + L.values; res.mismatches = res.mismatches + L.mismatches end
  res.seconds = (ftdi.now_ms() - t0) / 1000
  return res
end

-- ---------------- one image, with what the layers left behind ----------------
-- Runs the model's whole program on one image and reads back what the front end shows: the
-- digit, the ten scores, and the hidden layer. One USB transfer.
--   pixels   784 bytes as a string, or a pointer to them (grey values 0..255, row by row)
-- Returns { digit, clocks, scores = { [0] = ..., [9] = ... }, hidden = bytes or nil, hidden_kind }.
--   INT8 MLP   scores = the ten logits; hidden = 64 activations (0..127)
--   CNN        scores = the ten logits; hidden = the pooled map, 13 x 13 positions of 8 channels
--   BNN        scores = 2 * popcount + bias; hidden = the hidden bits, 64 per row of 8 bytes
--   LUT net    scores = the ten popcounts; no hidden layer is readable
function M.infer(dev, design, man, pixels)
  local buf = pixels
  if type(pixels) == 'string' then buf = ffi.new('uint8_t[784]'); ffi.copy(buf, pixels, 784) end
  local plan = M.run_plan(design, man)
  local region, data = M.input({ pixels = buf }, 0, design, man)
  local frames = link.write_frames(region, 0, data)
  local tx = { table.concat(frames), link.run_frame(plan.pc, 0), string.rep('\0', link.filler_for(plan.est, dev:sck_hz()) + 12) }
  local reads = {}
  local function queue(name, reg, offset, bytes)
    local r = { name = name, chunks = {} }
    for o = 0, bytes - 1, 255 do
      local nb = math.min(255, bytes - o)
      tx[#tx + 1] = link.read_frame(reg, offset + o, nb); r.chunks[#r.chunks + 1] = nb
    end
    reads[#reads + 1] = r
  end
  if design == 'int8' then queue('hidden', 'ACT_B', 0, man.l1_n_out); queue('scores8', 'ACT_A', 0, 10)
  elseif design == 'cnn' then queue('hidden', 'ACT_B', 0, man.pooled); queue('scores8', 'ACT_A', 0, 10)
  elseif design == 'bnn' then queue('hidden', 'BITS', 128, 8 * man.rows2); queue('scores32', 'TRACE', 0, 4 * man.n_out)
  else queue('scores32', 'TRACE', 0, 40) end

  local rx = dev:spi(table.concat(tx))
  local pos = 1
  for _ = 1, #frames do local _, nxt = link.expect(rx, pos, link.CMD.WRITE, 'the input write'); pos = nxt end
  local body, nxt = link.expect(rx, pos, link.CMD.RUN, 'the RUN'); pos = nxt
  local res = { digit = link.u32le(body, 1), clocks = link.u32le(body, 5), scores = {} }
  for _, r in ipairs(reads) do
    local parts = {}
    for _, nb in ipairs(r.chunks) do
      local b, nx = link.expect(rx, pos, link.CMD.READ, 'a read after the program')
      if #b ~= nb then error('a read returned ' .. #b .. ' bytes, expected ' .. nb, 0) end
      parts[#parts + 1] = b; pos = nx
    end
    local got = table.concat(parts)
    if r.name == 'hidden' then res.hidden = got
    elseif r.name == 'scores8' then for k = 0, 9 do res.scores[k] = link.i8(got:byte(k + 1)) end
    else for k = 0, 9 do res.scores[k] = link.i32le(got, 4 * k + 1) end end
  end
  res.hidden_kind = ({ int8 = 'activations', cnn = 'pooled', bnn = 'bits' })[design]
  return res
end

-- ---------------- experiment: the conv layer two ways ----------------
-- Runs the program at `pc` and returns the clocks the engines were busy (register ENG_BUSY).
local function engine_clocks(dev, pc, est)
  local before = link.regs(dev).ENG_BUSY
  link.run(dev, pc, 0, est)
  return (link.regs(dev).ENG_BUSY - before) % 2 ^ 32
end

-- The CNN's conv layer on the conv engine, and one 3x3 window of it as a 9-input fully connected
-- layer on the MATVEC engine (the "im2col" way: copy every window into a row, then multiply).
-- Needs the CNN design. Returns the measured engine clocks and the figures derived from them.
function M.im2col_experiment(dev, root)
  local dir = root .. '/' .. M.designs.cnn.model
  local man = M.read_manifest(dir)
  M.load_model(dev, 'cnn', dir, man)
  local prog, HALT = slurp(dir .. '/program.bin'), spec.assemble('HALT')
  local window = spec.assemble('MATVEC', { src = 1, dst = 2, relu = 1, shift = man.s1, n_in = 9, w_row = man.w_conv, n_groups = 1, param_base = man.p_conv })
  link.write(dev, 'PROGRAM', 16 * 28, prog:sub(1, 16) .. HALT .. window .. HALT)
  link.write(dev, 'ACT_A', 0, string.rep('\1', 784))
  local positions = 26 * 26
  local r = { positions = positions }
  r.conv_clocks  = engine_clocks(dev, 28, M.run_plan('cnn', man).est)
  r.patch_clocks = engine_clocks(dev, 30, 200)
  r.im2col_clocks = positions * r.patch_clocks
  r.ratio = r.im2col_clocks / r.conv_clocks
  r.copy_bytes = positions * 9                 -- the im2col matrix, which the 2,048-byte buffers cannot hold
  r.weight_reads_conv, r.weight_reads_im2col = 9, positions * 9
  return r
end

-- Status light check: run once, then read the light's state at fixed times. Expected: "working"
-- for at least 0.4 s, "ready" for 0.3 s, then idle. Returns ok and the states seen.
function M.led_check(dev)
  local regs = link.regs(dev)
  local pc = regs.CAPS.bnn and 8 or 0
  link.run(dev, pc, 0, 10500)
  local t0, seen, ok = ftdi.now_ms(), {}, true
  for _, at in ipairs{ 0, 200, 500, 650, 850 } do
    while ftdi.now_ms() - t0 < at do ftdi.sleep(2) end
    local st, want = link.regs(dev).STATUS.led, (at < 400) and 1 or ((at < 700) and 2 or 0)
    seen[#seen + 1] = string.format('+%d ms: %d', at, st)
    if st ~= want then ok = false end
  end
  return ok, seen
end

return M
