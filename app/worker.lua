-- The board thread of the front end. It owns the USB connection to the board, a UPduino through
-- its FTDI chip or a Fomu through its own USB port (orrery/board.lua): every access to the board
-- happens here, one request at a time, so the window never waits for the link.
--
-- Requests arrive as tables on the channel "orrery_req", answers leave on "orrery_res".
--   { op = 'poll' }                        is a board there, and which design is on it
--   { op = 'program', design = 'bnn' }     write that design's bitstream, then load its model
--   { op = 'setup' }                       a new UPduino: the default design and its model in flash
--   { op = 'infer', pixels = <784 bytes> } one image through the model
--   { op = 'bench', n = 1000, variant = 'single' }   the test set, compared with the Lua model
--   { op = 'layers', n = 100 }             every layer of n images against the reference model
--   { op = 'board', board = 'fomu' }       use this board while both are plugged in
--   { op = 'quit' }
-- Every answer carries op and ok. A failed request also carries err, and the cable is closed, so
-- that the next poll starts from a clean state. Long requests send { op = 'log', text = ... }.
local root, fused = ...
if not fused then package.path = root .. '/host/?.lua;' .. root .. '/?.lua;' .. package.path end

local ftdi  = require 'orrery.ftdi'
local link  = require 'orrery.link'
local npu   = require 'orrery.npu'
local flash = require 'orrery.flash'
local mnist = require 'orrery.mnist'
local board = require 'orrery.board'
local dfu   = require 'orrery.dfu'

local req = love.thread.getChannel('orrery_req')
local res = love.thread.getChannel('orrery_res')

local dev, design, man, set        -- open connection, design on the board, its manifest, the test set
local kind                         -- 'upduino' or 'fomu': the board last found
local want = os.getenv('ORRERY_BOARD')  -- the board to use when both are plugged in
local both = false                 -- both were plugged in at the last search
local model_ready = false          -- the design's model is in the chip's memories

local function log(text) res:push{ op = 'log', text = text } end
local function close() if dev then pcall(dev.close, dev); dev = nil end end
local function model_dir(d) return root .. '/' .. npu.model(d, kind) end

-- Opens the board if needed and asks the chip what it is. Returns the registers, or nil and why.
-- Without an open connection the board is looked for again, so that another board can be
-- plugged in. A Fomu in its boot loader counts as found, without a design.
local function identify()
  if not dev then
    local p = board.present()
    both = p.upduino and p.fomu
    local k = (want and p[want]) and want or (p.upduino and 'upduino') or (p.fomu and 'fomu') or nil
    if not k then return nil, 'no board found: neither a UPduino (' .. tostring(p.why) .. ') nor a Fomu' end
    if k ~= kind then kind, design, man, model_ready = k, nil, nil, false end
    if kind == 'fomu' and dfu.present() then
      design = nil
      return nil, 'the Fomu waits in its boot loader, Foboot: choose a design'
    end
    local ok, d = pcall(board.open, kind)
    if not ok then return nil, tostring(d) end
    dev = d
    -- a Fomu's design may have been loaded again meanwhile, by this program or another, and a
    -- design loaded afresh has no model
    if kind == 'fomu' then model_ready = false end
  end
  local regs, why = link.identify(dev)
  if not regs then return nil, why end
  local d = link.design(regs.CAPS)
  if d ~= design then design, man, model_ready = d, d and npu.read_manifest(model_dir(d)) or nil, false end
  return regs
end

-- The model reaches the chip in one of two ways: the default design loads it from flash when it
-- powers up, and every other design gets it over the link.
local function ensure_model(regs)
  if model_ready or not design then return end
  if design == 'int8' and regs.STATUS.boot == 1 then model_ready = true return end
  log('loading the model over the link')
  npu.load_model(dev, design, model_dir(design), man, regs.CAPS)
  model_ready = true
end

local function status(regs, why)
  local s = { op = 'status', ok = true, connected = regs ~= nil, why = why, design = design, board = kind, both = both }
  if regs then
    s.caps, s.boot, s.selftest = regs.CAPS, regs.STATUS.boot, regs.SELFTEST
    s.regs = { RESULT = regs.RESULT, CYCLES = regs.CYCLES, UPTIME = regs.UPTIME, RUNS = regs.RUNS, SEQ_BUSY = regs.SEQ_BUSY,
               ENG_BUSY = regs.ENG_BUSY, ENG_ISSUE = regs.ENG_ISSUE, LINK_RX = regs.LINK_RX, LINK_TX = regs.LINK_TX,
               frames = regs.LINK_FRAMES.frames, refused = regs.LINK_FRAMES.errors }
    s.version = regs.VERSION.major .. '.' .. regs.VERSION.minor
  end
  return s
end

local function write_flash(what, data, offset)
  log(string.format('writing %s (%d bytes)', what, #data))
  flash.write(data, offset, { log = function(t) log('  ' .. t) end })
end

local ops = {}

function ops.poll()
  local regs, why = identify()
  if not regs then close() end
  return status(regs, why)
end

function ops.program(r)
  assert(npu.designs[r.design], 'unknown design')
  close()             -- UPduino: the flash is reached over the same cable; Fomu: the port goes away
  if not kind then kind = assert(board.find()) end
  local name = npu.bitstream(r.design, kind)
  local data = npu.slurp(root .. '/bitstreams/' .. name .. '.bin')
  log(string.format('writing the %s bitstream (%d bytes)', name, #data))
  board.program(kind, data, function(t) log('  ' .. t) end)
  if kind == 'upduino' then
    ftdi.sleep(r.design == 'int8' and 500 or 300)     -- the FPGA configures, and the default design boots
  end
  design, model_ready = nil, false
  local regs, why = identify()
  if not regs then error('the new design does not answer: ' .. tostring(why), 0) end
  ensure_model(regs)
  return status(regs)
end

function ops.board(r)
  want = r.board
  close()
  local regs, why = identify()
  return status(regs, why)
end

function ops.setup()
  close()
  if kind == 'fomu' then error('a Fomu keeps no design of its own: choose one of the designs', 0) end
  write_flash('the npu bitstream', npu.slurp(root .. '/bitstreams/npu.bin'), 0)
  write_flash('the INT8 model', npu.slurp(root .. '/model/mlp/flash_model.bin'), flash.MODEL_OFFSET)
  ftdi.sleep(600)
  design, model_ready = nil, false
  local regs, why = identify()
  if not regs then error('the board does not answer after setup: ' .. tostring(why), 0) end
  log(string.format('boot self test: %d of %d', regs.SELFTEST.passed, regs.SELFTEST.total))
  if regs.STATUS.boot ~= 1 or regs.SELFTEST.passed ~= regs.SELFTEST.total then error('the board did not pass its self test', 0) end
  model_ready = true
  return status(regs)
end

function ops.infer(r)
  local regs, why = identify()
  if not regs or not design then error(why or 'no design on the board', 0) end
  ensure_model(regs)
  local t0 = ftdi.now_ms()
  local out = npu.infer(dev, design, man, r.pixels)
  return { op = 'infer', ok = true, digit = out.digit, clocks = out.clocks, scores = out.scores, hidden = out.hidden,
           hidden_kind = out.hidden_kind, ms = ftdi.now_ms() - t0, tag = r.tag, design = design }
end

function ops.bench(r)
  local regs, why = identify()
  if not regs or not design then error(why or 'no design on the board', 0) end
  ensure_model(regs)
  set = set or mnist.test_set(root)
  local b = npu.classify(dev, root, design, { n = r.n, variant = r.variant, load = false, set = set,
    progress = function(done, correct) res:push{ op = 'progress', done = done, correct = correct } end })
  return { op = 'bench', ok = true, design = design, variant = b.variant, n = b.n, correct = b.correct, agree = b.agree,
           clocks = b.cycles, seconds = b.seconds }
end

function ops.layers(r)
  local regs, why = identify()
  if not regs or not design then error(why or 'no design on the board', 0) end
  if design == 'lutnet' then error('the LUT network has no layers that can be read back', 0) end
  ensure_model(regs)
  set = set or mnist.test_set(root)
  local c = npu.check_layers(dev, root, design, { n = r.n, load = false, set = set })
  local layers = {}
  for k, L in ipairs(c.layers) do layers[k] = { what = L.what, values = L.values, differ = L.mismatches } end
  return { op = 'layers', ok = true, design = design, n = c.n, values = c.values, differ = c.mismatches, layers = layers, seconds = c.seconds }
end

while true do
  local r = req:demand()
  if r.op == 'quit' then close() break end
  local ok, out = pcall(ops[r.op], r)
  if ok then res:push(out)
  else
    close()
    res:push{ op = r.op, ok = false, err = tostring(out) }
  end
end
