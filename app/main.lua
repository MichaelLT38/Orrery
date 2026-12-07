-- Orrery front end: draw a digit and watch the chip classify it, look inside the design and the
-- model, measure the test set, switch between the four designs, set up a new board. The board is
-- a UPduino 3.0 or a Fomu PVT (orrery/board.lua); the worker finds which.
--
-- The window runs here. Everything that touches the board runs in the thread of worker.lua, and
-- the two exchange small tables over channels, so the window stays responsive during a transfer.
--
-- Layout of the folders: in the repository this file is app/main.lua and the host library is
-- host/orrery. In the packaged player both are inside the executable, and the bitstreams,
-- models and test images lie next to it.
local ffi = require 'ffi'

local fused = love.filesystem.isFused()
local root = fused and love.filesystem.getSourceBaseDirectory() or love.filesystem.getSource():gsub('[/\\][^/\\]+[/\\]?$', '')
root = root:gsub('\\', '/')
if not fused then package.path = root .. '/host/?.lua;' .. root .. '/?.lua;' .. package.path end

local npu   = require 'orrery.npu'
local mnist = require 'orrery.mnist'
local pre   = require 'pre'
local views = require 'views'

-- ---------------- look ----------------
-- Two sets of colours. The window starts in the theme that Windows uses for apps, or in the one
-- that ORRERY_THEME names (light or dark), and a button switches between them. The choice is not
-- saved, because the player writes nothing on the PC.
--   fill      a selected button          hot      a button under the mouse
--   active    a block of the diagram that is working
--   track     the empty part of a bar, a bit that is 0
--   ramp      the strong end of a scale that starts at `panel`
--   sheet, zero, pos, neg, bit_on, bit_off    the pictures of the "Model" tab (views.lua)
local THEMES = {
  light = {
    paper = { 0.95, 0.95, 0.93 }, panel = { 1, 1, 1 }, line = { 0.80, 0.80, 0.78 }, ink = { 0.13, 0.14, 0.17 },
    soft = { 0.42, 0.44, 0.48 }, accent = { 0.14, 0.36, 0.72 }, good = { 0.13, 0.55, 0.30 }, bad = { 0.78, 0.20, 0.18 },
    busy = { 0.85, 0.55, 0.10 }, pad = { 0.06, 0.06, 0.08 },
    fill = { 0.14, 0.36, 0.72 }, on_fill = { 1, 1, 1 }, hot = { 0.90, 0.93, 0.98 }, active = { 0.93, 0.96, 1.0 },
    track = { 0.89, 0.90, 0.92 }, ramp = { 0.14, 0.36, 0.72 },
    sheet = { 0.96, 0.96, 0.94 }, zero = { 1, 1, 1 }, pos = { 1, 0, 0 }, neg = { 0, 0, 1 },
    bit_on = { 0.12, 0.25, 0.50 }, bit_off = { 0.82, 0.87, 0.95 },
  },
  dark = {
    paper = { 0.11, 0.12, 0.14 }, panel = { 0.16, 0.17, 0.20 }, line = { 0.30, 0.32, 0.36 }, ink = { 0.90, 0.91, 0.93 },
    soft = { 0.62, 0.65, 0.70 }, accent = { 0.42, 0.62, 0.98 }, good = { 0.32, 0.76, 0.48 }, bad = { 0.95, 0.43, 0.40 },
    busy = { 0.95, 0.66, 0.22 }, pad = { 0.0, 0.0, 0.0 },
    fill = { 0.22, 0.42, 0.80 }, on_fill = { 1, 1, 1 }, hot = { 0.22, 0.25, 0.31 }, active = { 0.15, 0.21, 0.31 },
    track = { 0.25, 0.26, 0.30 }, ramp = { 0.55, 0.72, 1.0 },
    sheet = { 0.11, 0.12, 0.14 }, zero = { 0.20, 0.21, 0.24 }, pos = { 1.0, 0.36, 0.30 }, neg = { 0.38, 0.58, 1.0 },
    bit_on = { 0.62, 0.76, 1.0 }, bit_off = { 0.23, 0.27, 0.35 },
  },
}
local C, theme = {}, nil
local function use_theme(name)
  theme = name
  for k, v in pairs(THEMES[name]) do C[k] = v end
  love.graphics.setBackgroundColor(C.paper)
end
-- Windows: 0 in AppsUseLightTheme means that apps are dark
local function system_theme()
  local ok, dark = pcall(function()
    ffi.cdef [[ long RegGetValueA(void *key, const char *sub, const char *value, unsigned long flags, unsigned long *type, void *data, unsigned long *size); ]]
    local data, size = ffi.new('unsigned long[1]'), ffi.new('unsigned long[1]', 4)
    local HKEY_CURRENT_USER = ffi.cast('void *', ffi.cast('intptr_t', -2147483647))       -- (LONG) 0x80000001
    local RRF_RT_REG_DWORD = 0x10
    local rc = ffi.load('advapi32').RegGetValueA(HKEY_CURRENT_USER, 'Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize',
                                                 'AppsUseLightTheme', RRF_RT_REG_DWORD, nil, data, size)
    return rc == 0 and data[0] == 0
  end)
  return (ok and dark) and 'dark' or 'light'
end
local F = {}
local function color(c, a) love.graphics.setColor(c[1], c[2], c[3], a or 1) end
local function mix(a, b, t) return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t } end

local DESIGNS = {
  int8   = { name = 'npu',     title = 'INT8 MLP',      note = '784-64-10 on eight multiplier lanes' },
  bnn    = { name = 'npu_bnn', title = 'Binarized MLP', note = '784-256-10 with XNOR and popcount' },
  cnn    = { name = 'npu_cnn', title = 'CNN',           note = '3 x 3 convolution, pooling, one dense layer' },
  lutnet = { name = 'lutnet',  title = 'LUT network',   note = 'the trained truth tables are the logic cells' },
}
local ORDER = { 'int8', 'bnn', 'cnn', 'lutnet' }
local TABS = { 'Draw', 'Inside', 'Model', 'Measure' }

-- ---------------- state ----------------
local req, res
local S = {
  tab = 'Draw', pending = 0, busy = nil, log = {}, status = { connected = false },
  poll_t = 0, infer_t = 0, tag = 0, test_i = 0, source = 'drawing', bench = {}, progress = nil, manifests = {}, weights = {},
}
local pad = { size = 280, show = 392, dirty = false, last = nil, empty = true }
local set                                    -- MNIST test images, or nil if not found
local mouse = { clicked = false }

local function log(text)
  S.log[#S.log + 1] = text
  while #S.log > 9 do table.remove(S.log, 1) end
end
local function send(r) S.pending = S.pending + 1; req:push(r) end
-- The folder of a design's model on the board in use: the Fomu has its own LUT network.
local function model_dir(d) return root .. '/' .. npu.model(d, S.status.board) end
local function manifest(d)
  local key = (S.status.board or '') .. d
  if not S.manifests[key] then
    local ok, m = pcall(npu.read_manifest, model_dir(d))
    S.manifests[key] = ok and m or {}
  end
  return S.manifests[key]
end
local function commas(n)
  local s, k = string.format('%d', n)
  repeat s, k = s:gsub('^(%d+)(%d%d%d)', '%1,%2') until k == 0
  return s
end

-- ---------------- the input image ----------------
local input = { bytes = string.rep('\0', 784), image = nil }
local function set_input(bytes)
  input.bytes = bytes
  local data = love.image.newImageData(28, 28)
  local binary = S.status.design == 'bnn' or S.status.design == 'lutnet'
  for i = 0, 783 do
    local v = bytes:byte(i + 1)
    if binary then v = v >= 128 and 255 or 0 end
    data:setPixel(i % 28, math.floor(i / 28), v / 255, v / 255, v / 255, 1)
  end
  input.image = love.graphics.newImage(data)
  input.image:setFilter('nearest', 'nearest')
end
local function classify()
  if S.status.connected and S.status.design and not S.busy then
    S.tag = S.tag + 1
    S.sent = input.bytes
    send{ op = 'infer', pixels = input.bytes, tag = S.tag }
  end
end
-- The chip of the LUT network returns only the ten counts. The 500 second-layer outputs behind
-- them are computed here by the Lua model of the same tables (orrery/refmodel.lua).
local lutrefs = {}
local function lut_votes(bytes)
  local dir = model_dir('lutnet')
  if lutrefs[dir] == nil then
    local ok, m = pcall(function() return require('orrery.refmodel').load('lutnet', dir) end)
    lutrefs[dir] = ok and m or false
  end
  local lutref = lutrefs[dir]
  if not lutref then return nil end
  local px = ffi.new('uint8_t[784]')
  ffi.copy(px, bytes, 784)
  lutref:predict(px)
  local v = {}
  for k = 0, lutref.man.n2 - 1 do v[k] = lutref.h2[k] end
  return v, lutref.man.group
end
local function clear_pad()
  love.graphics.setCanvas(pad.canvas); love.graphics.clear(0, 0, 0, 0); love.graphics.setCanvas()
  pad.empty, pad.dirty, S.source, S.result = true, false, 'drawing', nil
  set_input(string.rep('\0', 784))
end
-- One step of a stroke on the pad, in the pad's own pixels. The pen draws white ink, the eraser
-- makes the pad transparent again, which is what the preprocessing (pre.lua) reads as no ink.
local PEN, ERASER = 10, 16                   -- radius
local function stroke(x, y, erase)
  local r = erase and ERASER or PEN
  love.graphics.setCanvas(pad.canvas)
  if erase then love.graphics.setBlendMode('replace'); love.graphics.setColor(0, 0, 0, 0)
  else love.graphics.setColor(1, 1, 1, 1) end
  love.graphics.setLineWidth(2 * r); love.graphics.setLineJoin('bevel')
  if pad.last then love.graphics.line(pad.last[1], pad.last[2], x, y) end
  love.graphics.circle('fill', x, y, r)
  love.graphics.setBlendMode('alpha'); love.graphics.setLineWidth(1)
  love.graphics.setCanvas()
  pad.last, pad.dirty = { x, y }, true
end
local function show_test_image(i)
  if not set then return end
  S.test_i = (i + set.n) % set.n
  S.source = 'test'
  set_input(set.image(S.test_i))
  -- the pad shows the test image itself
  love.graphics.setCanvas(pad.canvas); love.graphics.clear(0, 0, 0, 0)
  local bytes = input.bytes
  for k = 0, 783 do
    local v = bytes:byte(k + 1)
    if v > 0 then love.graphics.setColor(1, 1, 1, v / 255); love.graphics.rectangle('fill', (k % 28) * 10, math.floor(k / 28) * 10, 10, 10) end
  end
  love.graphics.setCanvas()
  pad.empty = false
  classify()
end

-- ---------------- widgets ----------------
local function inside(x, y, w, h)
  local mx, my = love.mouse.getPosition()
  return mx >= x and mx < x + w and my >= y and my < y + h
end
local function button(label, x, y, w, h, enabled, selected)
  enabled = enabled ~= false
  local hot = enabled and inside(x, y, w, h)
  color(selected and C.fill or (hot and C.hot or C.panel))
  love.graphics.rectangle('fill', x, y, w, h, 5, 5)
  color(selected and C.fill or C.line)
  love.graphics.rectangle('line', x, y, w, h, 5, 5)
  color(selected and C.on_fill or (enabled and C.ink or C.line))
  love.graphics.setFont(F.body)
  love.graphics.printf(label, x, y + (h - F.body:getHeight()) / 2, w, 'center')
  return hot and mouse.clicked
end
local function text(s, x, y, font, c, limit, align)
  love.graphics.setFont(font or F.body); color(c or C.ink)
  if limit then love.graphics.printf(s, x, y, limit, align or 'left') else love.graphics.print(s, x, y) end
end
local function panel(x, y, w, h)
  color(C.panel); love.graphics.rectangle('fill', x, y, w, h, 6, 6)
  color(C.line); love.graphics.rectangle('line', x, y, w, h, 6, 6)
end

-- ---------------- messages from the board thread ----------------
local function on_message(m)
  if m.op == 'log' then log(m.text) return end
  if m.op == 'progress' then S.progress = m return end
  S.pending = math.max(0, S.pending - 1)
  if not m.ok then
    log('error: ' .. tostring(m.err))
    S.status = { connected = false, why = m.err }
    S.busy, S.progress = nil, nil
    return
  end
  if m.op == 'status' then
    local before = S.status.design
    S.status = m
    if S.busy == 'program' or S.busy == 'setup' then S.busy = nil; log('ready: ' .. (m.design and npu.bitstream(m.design, m.board) or 'no design')) end
    if m.design ~= before then S.result = nil; set_input(input.bytes); if not pad.empty then classify() end end
  elseif m.op == 'infer' then
    if m.tag == S.tag then
      S.result = m
      if m.design == 'lutnet' and S.sent then m.votes, m.group = lut_votes(S.sent) end
    end
  elseif m.op == 'bench' then
    S.busy, S.progress = nil, nil
    table.insert(S.bench, 1, m)
    while #S.bench > 8 do table.remove(S.bench) end
  elseif m.op == 'layers' then
    S.busy = nil
    S.layers = m
  end
end

-- ---------------- LÖVE callbacks ----------------
function love.load()
  local wanted = os.getenv('ORRERY_THEME')
  use_theme(THEMES[wanted or ''] and wanted or system_theme())
  F.small, F.body, F.head, F.big, F.digit = love.graphics.newFont(12), love.graphics.newFont(14), love.graphics.newFont(18),
                                            love.graphics.newFont(26), love.graphics.newFont(150)
  pad.canvas = love.graphics.newCanvas(pad.size, pad.size)
  local ok, s = pcall(mnist.test_set, root)
  set = ok and s or nil
  if not ok then log('no test images found: ' .. tostring(s):sub(1, 90)) end
  set_input(input.bytes)
  req, res = love.thread.getChannel('orrery_req'), love.thread.getChannel('orrery_res')
  love.thread.newThread('worker.lua'):start(root, fused)
  send{ op = 'poll' }
end

function love.threaderror(_, err) log('board thread stopped: ' .. tostring(err)) end
function love.quit() req:push{ op = 'quit' } end
function love.mousereleased(_, _, b)
  if b == 1 then mouse.clicked = true end
  if b == 1 or b == 2 then pad.last = nil end
end

function love.update(dt)
  while true do
    local m = res:pop()
    if not m then break end
    on_message(m)
  end
  -- watch the board: once a second, four times a second on the "Inside" tab
  S.poll_t = S.poll_t + dt
  if S.pending == 0 and not S.busy and S.poll_t > (S.tab == 'Inside' and 0.25 or 1.0) then S.poll_t = 0; send{ op = 'poll' } end

  -- on the pad the left button draws and the right button erases
  local px, py = pad.x, pad.y
  local draw, erase = love.mouse.isDown(1), love.mouse.isDown(2)
  if px and S.tab == 'Draw' and (draw or erase) and inside(px, py, pad.show, pad.show) then
    local mx, my = love.mouse.getPosition()
    if draw then
      if S.source == 'test' then clear_pad() end      -- a drawing starts on an empty pad
      pad.empty = false
    end
    S.source = 'drawing'                              -- erasing edits a test image in place
    stroke((mx - px) * pad.size / pad.show, (my - py) * pad.size / pad.show, not draw)
  end
  -- a changed drawing is classified at most seven times a second, and only when the board is free
  S.infer_t = S.infer_t + dt
  if pad.dirty and S.infer_t > 0.14 and S.pending == 0 then
    S.infer_t, pad.dirty = 0, false
    local bytes, empty = pre.digit(pad.canvas:newImageData())
    set_input(bytes)
    if empty then
      pad.empty, S.result = true, nil
      S.tag = S.tag + 1                                -- an answer still on its way is for the old drawing
    else
      classify()
    end
  end
end

-- ---------------- left column: the board ----------------
local function draw_board(x, y, w, h)
  panel(x, y, w, h)
  local st = S.status
  local fomu = st.board == 'fomu'
  text(fomu and 'Board: Fomu' or 'Board', x + 16, y + 12, F.head)
  if st.both and button(fomu and 'Use the UPduino' or 'Use the Fomu', x + w - 160, y + 10, 120, 26, not S.busy and S.pending == 0) then
    send{ op = 'board', board = fomu and 'upduino' or 'fomu' }
  end
  local dot = S.busy and C.busy or (st.connected and C.good or C.bad)
  color(dot); love.graphics.circle('fill', x + w - 26, y + 24, 7)
  local line
  if S.busy == 'program' or S.busy == 'setup' then line = 'writing to the board ...'
  elseif st.connected and st.design then line = 'connected, contract version ' .. (st.version or '?')
  elseif st.connected then line = 'connected, unknown design'
  else line = 'not connected' end
  text(line, x + 16, y + 40, F.small, C.soft)
  if not st.connected and st.why then text(tostring(st.why):sub(1, 130), x + 16, y + 58, F.small, C.bad, w - 32) end

  text('Design on the board', x + 16, y + 100, F.small, C.soft)
  local by = y + 120
  for _, d in ipairs(ORDER) do
    local info = DESIGNS[d]
    local current = st.connected and st.design == d
    if button(info.title, x + 16, by, w - 32, 34, not S.busy and S.pending == 0, current) and not current then
      S.busy = 'program'; log('switching to ' .. info.name); send{ op = 'program', design = d }
    end
    text(info.note, x + 16, by + 37, F.small, C.soft, w - 32)
    by = by + 68
  end
  if fomu then
    text('A Fomu starts its own boot loader, Foboot, when it is plugged in, and a design chosen here is ' ..
         'loaded through it. The design stays until the Fomu is unplugged.', x + 16, by + 6, F.small, C.soft, w - 32)
  else
    if button('Set up a new board', x + 16, by + 6, w - 32, 34, not S.busy and S.pending == 0) then
      S.busy = 'setup'; log('setting up the board'); send{ op = 'setup' }
    end
    text('Writes the default design and its model into the flash chip of a board that has never been used.', x + 16, by + 46, F.small, C.soft, w - 32)
  end

  text('Log', x + 16, y + h - 196, F.small, C.soft)
  love.graphics.setScissor(x + 8, y + h - 184, w - 16, 176)             -- long lines end at the edge of the panel
  for i, l in ipairs(S.log) do text(l, x + 16, y + h - 180 + (i - 1) * 18, F.small, l:find('^error') and C.bad or C.ink) end
  love.graphics.setScissor()
end

-- ---------------- tab: Draw ----------------
local function draw_votes(r, x, y)
  local G = r.group
  text('Second layer, computed on the PC from the same tables. One row of ' .. G .. ' neurons per digit, lit = 1.', x, y, F.small, C.soft, 470)
  local differ = 0
  for c = 0, 9 do
    local count = 0
    text(tostring(c), x, y + 34 + c * 12, F.small, c == r.digit and C.accent or C.soft)
    for j = 0, G - 1 do
      local on = r.votes[c * G + j] == 1
      if on then count = count + 1 end
      color(on and (c == r.digit and C.accent or C.soft) or C.track)
      love.graphics.rectangle('fill', x + 16 + j * 9, y + 36 + c * 12, 8, 10)
    end
    if count ~= r.scores[c] then differ = differ + 1 end
  end
  text(differ == 0 and 'The lit neurons of each row add up to the score that the chip returned.'
       or (differ .. ' rows do not add up to the scores that the chip returned.'), x, y + 162, F.small, differ == 0 and C.soft or C.bad, 470)
end

local function draw_hidden(r, x, y)
  if r.votes then draw_votes(r, x, y) return end
  if not r.hidden then return end
  local kind, h = r.hidden_kind, r.hidden
  if kind == 'activations' then
    text('Hidden layer: 64 activations', x, y, F.small, C.soft)
    for n = 0, #h - 1 do
      local v = h:byte(n + 1) / 127
      color(mix(C.panel, C.ramp, v)); love.graphics.rectangle('fill', x + (n % 16) * 22, y + 20 + math.floor(n / 16) * 22, 20, 20)
    end
  elseif kind == 'bits' then
    text('Hidden layer: ' .. (#h * 8) .. ' bits', x, y, F.small, C.soft)
    for n = 0, #h * 8 - 1 do
      local one = math.floor(h:byte(math.floor(n / 8) + 1) / 2 ^ (n % 8)) % 2 == 1
      color(one and C.accent or C.track); love.graphics.rectangle('fill', x + (n % 32) * 11, y + 20 + math.floor(n / 32) * 11, 10, 10)
    end
  elseif kind == 'pooled' then
    text('After convolution and pooling: 8 channels of 13 x 13', x, y, F.small, C.soft)
    for c = 0, 7 do
      for p = 0, 168 do
        local v = h:byte(p * 8 + c + 1) / 127
        color(mix(C.panel, C.ramp, v))
        love.graphics.rectangle('fill', x + c * 58 + (p % 13) * 4, y + 20 + math.floor(p / 13) * 4, 4, 4)
      end
    end
  end
end

local function draw_tab_draw(x, y, w, h)
  pad.x, pad.y = x, y + 34
  text('Draw a digit', x, y, F.head)
  color(C.pad); love.graphics.rectangle('fill', pad.x, pad.y, pad.show, pad.show)
  color(C.line); love.graphics.rectangle('line', pad.x - 0.5, pad.y - 0.5, pad.show + 1, pad.show + 1)
  love.graphics.setColor(1, 1, 1, 1); love.graphics.setBlendMode('alpha', 'premultiplied')
  love.graphics.draw(pad.canvas, pad.x, pad.y, 0, pad.show / pad.size)
  love.graphics.setBlendMode('alpha')
  if love.mouse.isDown(2) and inside(pad.x, pad.y, pad.show, pad.show) then
    local mx, my = love.mouse.getPosition()
    love.graphics.setScissor(pad.x, pad.y, pad.show, pad.show)
    love.graphics.setColor(0.6, 0.6, 0.6, 1); love.graphics.circle('line', mx, my, ERASER * pad.show / pad.size)
    love.graphics.setScissor()
  end
  local by = pad.y + pad.show + 12
  text('The left mouse button draws, the right one erases.', x, by + 42, F.small, C.soft)
  if button('Clear', x, by, 90, 32) then clear_pad() end
  if set then
    if button('<', x + 110, by, 36, 32) then show_test_image(S.test_i - 1) end
    if button('Test image ' .. S.test_i, x + 150, by, 150, 32) then show_test_image(love.math.random(0, set.n - 1)) end
    if button('>', x + 304, by, 36, 32) then show_test_image(S.test_i + 1) end
    if S.source == 'test' then text('label ' .. set.label(S.test_i), x + 352, by + 8, F.body, C.soft) end
  end
  -- what the chip receives
  local tx = x + pad.show + 28
  text('The chip receives', tx, y, F.head)
  love.graphics.setColor(1, 1, 1, 1)
  if input.image then love.graphics.draw(input.image, tx, y + 34, 0, 5, 5) end
  local d = S.status.design
  text(d == 'bnn' and '28 x 28 pixels, one bit each' or d == 'lutnet' and '24 x 24 of these bits' or '28 x 28 pixels, 7 bits each',
       tx, y + 34 + 146, F.small, C.soft)

  -- the answer
  local ax = tx + 210
  text('The chip answers', ax, y, F.head)
  local r = S.result
  if r and r.design == d then
    text(tostring(r.digit), ax, y + 20, F.digit, C.accent)
    text(string.format('%s clocks = %.1f us at 24 MHz', commas(r.clocks), r.clocks / 24), ax, y + 196, F.body)
    text(string.format('%.1f ms with the link', r.ms), ax, y + 216, F.small, C.soft)
    -- ten scores
    local lo, hi = math.huge, -math.huge
    for k = 0, 9 do lo, hi = math.min(lo, r.scores[k]), math.max(hi, r.scores[k]) end
    local sx, sy = tx, y + 250
    text(d == 'lutnet' and 'Scores: neurons that voted for each digit' or d == 'bnn' and 'Scores of the output layer' or 'Logits of the output layer',
         sx, sy, F.small, C.soft)
    for k = 0, 9 do
      local frac = (hi > lo) and (r.scores[k] - lo) / (hi - lo) or 0
      local bx = sx + k * 44
      color(C.track); love.graphics.rectangle('fill', bx, sy + 22, 34, 110)
      color(k == r.digit and C.accent or C.soft); love.graphics.rectangle('fill', bx, sy + 22 + 110 * (1 - frac), 34, 110 * frac)
      text(tostring(k), bx, sy + 136, F.body, k == r.digit and C.accent or C.ink, 34, 'center')
      text(tostring(r.scores[k]), bx - 5, sy + 154, F.small, C.soft, 44, 'center')
    end
    draw_hidden(r, tx, sy + 190)
  elseif not S.status.connected then
    text('No board answers. Plug it in, or choose "Set up a new board".', ax, y + 40, F.body, C.soft, 300)
  else
    text('Draw in the black square, or pick a test image.', ax, y + 40, F.body, C.soft, 300)
  end
end

-- ---------------- tab: Inside ----------------
local function box(title, lines, x, y, w, h, active)
  color(active and C.active or C.panel); love.graphics.rectangle('fill', x, y, w, h, 6, 6)
  color(active and C.accent or C.line); love.graphics.rectangle('line', x, y, w, h, 6, 6)
  text(title, x + 10, y + 8, F.body, active and C.accent or C.ink)
  for i, l in ipairs(lines) do text(l, x + 10, y + 12 + i * 18, F.small, C.soft) end
end
local function arrow(x1, y1, x2, y2)
  color(C.soft); love.graphics.setLineWidth(2); love.graphics.line(x1, y1, x2, y2); love.graphics.setLineWidth(1)
  local a = math.atan2(y2 - y1, x2 - x1)
  love.graphics.polygon('fill', x2, y2, x2 - 9 * math.cos(a - 0.4), y2 - 9 * math.sin(a - 0.4), x2 - 9 * math.cos(a + 0.4), y2 - 9 * math.sin(a + 0.4))
end

local function draw_tab_inside(x, y, w, h)
  text('Inside the design', x, y, F.head)
  local st = S.status
  if not (st.connected and st.regs) then text('No board answers.', x, y + 40, F.body, C.soft) return end
  local r, d, caps = st.regs, st.design, st.caps or {}
  text('The counters are registers of the chip, read over the link four times a second.', x, y + 26, F.small, C.soft)
  local top = y + 64
  if st.board == 'fomu' then box('PC', { 'USB serial port', 'to the FPGA itself' }, x, top, 130, 92)
  else box('PC', { 'USB, FT232H', 'SPI at 5 MHz' }, x, top, 130, 92) end
  arrow(x + 130, top + 46, x + 170, top + 46)
  box('Link', { commas(r.LINK_RX) .. ' bytes in', commas(r.LINK_TX) .. ' bytes out', commas(r.frames) .. ' frames, ' .. r.refused .. ' refused' },
      x + 170, top, 210, 92, true)
  arrow(x + 380, top + 46, x + 420, top + 46)
  box('Registers', { 'programs run: ' .. commas(r.RUNS), string.format('up for %.0f s', r.UPTIME / 24e6) }, x + 420, top, 200, 92)

  local mid = top + 140
  arrow(x + 275, top + 92, x + 275, mid)
  if d == 'lutnet' then
    box('Input register', { '576 bits' }, x + 170, mid, 210, 92)
    arrow(x + 380, mid + 46, x + 420, mid + 46)
    local lm = manifest('lutnet')
    box('LUT network', { string.format('%s + %s truth tables', commas(lm.n1 or 0), commas(lm.n2 or 0)), 'ten popcounts, then the largest',
                         string.format('last image: %d clocks', r.CYCLES) }, x + 420, mid, 300, 92, true)
  else
    box('Memories', { 'weights: 128 KB', 'two activation buffers', 'parameters, trace, program' }, x + 170, mid, 210, 92)
    arrow(x + 380, mid + 34, x + 420, mid + 34); arrow(x + 420, mid + 58, x + 380, mid + 58)
    local engine = d == 'int8' and 'MATVEC engine' or d == 'cnn' and 'CONV and MATVEC engines' or d == 'bnn' and 'XNOR-popcount engine' or 'Engine'
    local share = r.ENG_BUSY > 0 and 100 * r.ENG_ISSUE / r.ENG_BUSY or 0
    box(engine, { string.format('busy for %s clocks', commas(r.ENG_BUSY)),
                  d == 'bnn' and '64 weight bits per clock' or string.format('operands in %.1f %% of them', share) }, x + 420, mid, 300, 92, true)
    box('Sequencer', { string.format('last program: %s clocks', commas(r.CYCLES)), string.format('result %d', r.RESULT % 2 ^ 16) }, x + 420, mid + 122, 300, 70)
    arrow(x + 570, mid + 122, x + 570, mid + 92)
    if (caps.pes or 0) > 0 then
      for k = 0, caps.pes - 1 do
        color(C.panel); love.graphics.rectangle('fill', x + 756 + (k % 4) * 42, mid + math.floor(k / 4) * 46, 36, 40, 4, 4)
        color(C.accent); love.graphics.rectangle('line', x + 756 + (k % 4) * 42, mid + math.floor(k / 4) * 46, 36, 40, 4, 4)
        text('PE', x + 756 + (k % 4) * 42, mid + 12 + math.floor(k / 4) * 46, F.small, C.accent, 36, 'center')
      end
      arrow(x + 720, mid + 46, x + 752, mid + 46)
      text(string.format('%d processing elements, one multiplier block each, with accumulators of %d bits.%s', caps.pes, (caps.acc_bits or 0) + 1,
           caps.dual and ' In dual mode a block makes two 8 x 8 products.' or ''), x + 756, mid + 100, F.small, C.soft, 164)
    end
  end
  local e = {}
  for _, k in ipairs{ 'matvec', 'conv', 'bnn', 'lutnet', 'dual', 'stage', 'boot' } do if caps[k] then e[#e + 1] = k end end
  text('This bitstream contains: ' .. table.concat(e, ', ') .. '.', x, y + h - 60, F.body)
  if d == 'int8' then
    text(({ [0] = 'The boot loader is still reading the flash.', 'The model was loaded from flash at power-up; self test ' ..
            (st.selftest and (st.selftest.passed .. ' of ' .. st.selftest.total) or '') .. '.', 'The flash holds no usable model.', '' })[st.boot] or '',
         x, y + h - 38, F.body, C.soft)
  end
end

-- ---------------- tab: Model ----------------
local function diverging(v) return v >= 0 and mix(C.zero, C.pos, math.min(v, 1)) or mix(C.zero, C.neg, math.min(-v, 1)) end

-- A table of the LUT network drawn as 4 x 4 squares of `size` pixels: entry a at row a // 4, column a % 4
local function draw_table(t, px, py, size)
  for a = 0, 15 do
    color(math.floor(t / 2 ^ a) % 2 == 1 and C.bit_on or C.bit_off)
    love.graphics.rectangle('fill', px + (a % 4) * size, py + math.floor(a / 4) * size, size - 1, size - 1)
  end
end

-- The 5 x 5 square of layer-1 neuron k: grey, with its four pixels coloured by their effect,
-- scaled to the strongest. `size` pixels per pixel; `numbers` writes the number of each input.
local function draw_square(L, k, px, py, size, numbers)
  local m = L.model
  local y0, x0 = views.square(m, k)
  color(C.track); love.graphics.rectangle('fill', px, py, 5 * size, 5 * size)
  local e, peak = {}, 0
  for i = 0, 3 do e[i] = views.effect(m.t1[k], i); peak = math.max(peak, math.abs(e[i])) end
  for i = 0, 3 do
    local p = m.i1[4 * k + i]
    local v = peak > 0 and e[i] / peak or 0
    local qx, qy = px + (p % 28 - x0) * size, py + (math.floor(p / 28) - y0) * size
    color(diverging(v)); love.graphics.rectangle('fill', qx, qy, size - 1, size - 1)
    if numbers then text(tostring(i + 1), qx, qy + (size - F.small:getHeight()) / 2, F.small, math.abs(v) > 0.5 and C.on_fill or C.ink, size - 1, 'center') end
  end
end

-- The neuron under the mouse, enlarged, in a column `cw` wide
local function draw_neuron(L, layer, k, px, py, cw)
  local m = L.model
  local tab, idx = layer == 1 and m.t1 or m.t2, layer == 1 and m.i1 or m.i2
  local t = tab[k]
  local title = layer == 1 and string.format('Layer-1 neuron %d', k) or string.format('Layer-2 neuron %d, a voter for %d', k, math.floor(k / L.group))
  text(title, px, py, F.body, C.ink, cw)
  local _, tl = F.body:getWrap(title, cw)
  local ty = py + #tl * F.body:getHeight() + 8
  if layer == 1 then
    draw_square(L, k, px, ty, 14, true)
    draw_table(t, px + 86, ty + 7, 14)
  else
    draw_table(t, px, ty, 14)
  end
  -- the four inputs: a number, where it comes from, its effect
  local ly = ty + (layer == 1 and 82 or 66)
  text('input', px, ly, F.small, C.soft); text(layer == 1 and 'row, column' or 'neuron', px + 40, ly, F.small, C.soft)
  text('effect', px + cw - 44, ly, F.small, C.soft)
  local pitch = layer == 1 and 16 or 24
  for i = 0, 3 do
    local p, yy = idx[4 * k + i], ly + 18 + i * pitch
    text(tostring(i + 1), px, yy, F.small, C.ink)
    if layer == 1 then
      text(string.format('%d, %d', math.floor(p / 28), p % 28), px + 40, yy, F.small, C.ink)
    else
      draw_square(L, p, px + 40, yy - 3, 4, false)
      text(tostring(p), px + 70, yy, F.small, C.ink)
    end
    local e = views.effect(t, i)                            -- a multiple of 1/8, printed exactly
    text(e == 0 and '0' or string.format('%+g', e), px + cw - 44, yy, F.small, C.ink)
  end
  local note = string.format('Table %04X. Its entry is 8 x input 1 + 4 x input 2 + 2 x input 3 + input 4.', t)
  text(note, px, ly + 26 + 4 * pitch, F.small, C.soft, cw)
end

-- The LUT network: its tables as stored, what its first layer reads, how often each pixel is read
local function draw_lut(L, x, iy, w)
  local w1, w2, w3 = L.tables1:getWidth() * 2, L.reads1:getWidth() * 2, L.tables2:getWidth() * 2
  local top, x2 = iy + 36, x + w1 + 24
  local function picture(img, px, py, scale) love.graphics.setColor(1, 1, 1, 1); love.graphics.draw(img, px, py, 0, scale, scale) end
  text(string.format('Layer 1 as stored, %s tables of 16 bits', commas(L.n1)), x, iy, F.small, C.soft, w1)
  picture(L.tables1, x, top, 2)
  text('The four pixels that each layer-1 neuron reads, within a 5 x 5 square of the image', x2, iy, F.small, C.soft, w2)
  picture(L.reads1, x2, top, 2)
  local y2 = top + L.reads1:getHeight() * 2 + 22
  -- the caption wraps when the layer is narrow (32 tables per digit on the Fomu), and the picture follows it
  local cap2 = string.format('Layer 2 as stored, %d tables per digit, one row per digit from 0 at the top to 9', L.group)
  local _, cap2_lines = F.small:getWrap(cap2, w3)
  local p2 = y2 + math.max(22, #cap2_lines * F.small:getHeight() + 6)
  text(cap2, x, y2, F.small, C.soft, w3)
  picture(L.tables2, x, p2, 2)
  local x3 = x + w3 + 24
  text('Layer-1 neurons per pixel', x3, y2, F.small, C.soft, 220)
  picture(L.fanout, x3, y2 + 22, 4)
  text(string.format('1 to %d per pixel, %d pixels none', L.most_reads, L.unread), x3, y2 + 22 + 112 + 4, F.small, C.soft, 220)

  -- the neuron under the mouse, outlined in every picture that shows it
  local mx, my = love.mouse.getPosition()
  local function under(px, py, pitch, cols, n)
    if mx < px or my < py then return nil end
    local c, r = math.floor((mx - px) / pitch), math.floor((my - py) / pitch)
    if c < cols and r * cols + c < n then return r * cols + c end
  end
  local layer, k = 1, under(x, top, 10, 32, L.n1) or under(x2, top, 12, 32, L.n1)
  if not k then layer, k = 2, under(x, p2, 10, L.group, L.n2) end
  if not k and S.lut_pick then layer, k = S.lut_pick[1], S.lut_pick[2] end       -- the tour points without a mouse
  if k then
    color(C.accent)
    if layer == 1 then
      love.graphics.rectangle('line', x + (k % 32) * 10 - 1.5, top + math.floor(k / 32) * 10 - 1.5, 11, 11)
      love.graphics.rectangle('line', x2 + (k % 32) * 12 - 1.5, top + math.floor(k / 32) * 12 - 1.5, 13, 13)
    else
      love.graphics.rectangle('line', x + (k % L.group) * 10 - 1.5, p2 + math.floor(k / L.group) * 10 - 1.5, 11, 11)
    end
  end

  local caption = string.format('Each table is drawn as a 4 x 4 square of its 16 entries, and an entry of 1 is %s. ' ..
    'In the middle picture a pixel is red if the neuron\'s output rises when the pixel is ink and blue if it falls, ' ..
    'averaged over the other three inputs, and each square is scaled to its strongest input. Grey pixels are not read. ' ..
    '%d neurons respond only to combinations of their inputs and show no colour. The neurons follow the positions of ' ..
    'their patches row by row. Point at a neuron to see it enlarged.', theme == 'dark' and 'bright' or 'dark', L.no_single)
  local cx = x2 + w2 + 24
  local cw = w - (cx - x)
  if cw >= 170 then
    text(caption, cx, iy, F.small, C.soft, cw)
    local _, lines = F.small:getWrap(caption, cw)
    if k then draw_neuron(L, layer, k, cx, iy + #lines * F.small:getHeight() + 16, cw) end
  else
    text(caption, x, math.max(p2 + L.tables2:getHeight() * 2, y2 + 22 + 112) + 30, F.small, C.soft, w)
  end
end

local function draw_tab_model(x, y, w, h)
  local d = S.status.design
  text('The model', x, y, F.head)
  if not d then text('No design on the board.', x, y + 40, F.body, C.soft) return end
  local man = manifest(d)
  local key = (S.status.board or '') .. d
  if S.weights[key] == nil then
    local ok, v = pcall(views.weights, d, model_dir(d), man, C)
    S.weights[key] = ok and v or { caption = 'The model files could not be read: ' .. tostring(v) }
  end
  local v = S.weights[key]
  local acc = man.int8_test_acc or man.int_test_acc or man.test_acc
  text(DESIGNS[d].title .. ': ' .. DESIGNS[d].note .. (acc and string.format('. Accuracy on the 10,000 test images: %.2f %%.', 100 * acc) or ''),
       x, y + 28, F.body, C.ink, w)
  local iy = y + 62
  local function picture(img, px, py, scale) love.graphics.setColor(1, 1, 1, 1); love.graphics.draw(img, px, py, 0, scale, scale) end
  if v.lut then draw_lut(v.lut, x, iy, w)
  elseif v.image then
    local scale = math.max(1, math.floor(math.min((w - 300) / v.image:getWidth(), (h - 120) / v.image:getHeight())))
    love.graphics.setColor(1, 1, 1, 1); love.graphics.draw(v.image, x, iy, 0, scale, scale)
    text(v.caption, x + v.image:getWidth() * scale + 20, iy, F.small, C.soft, 260)
  else
    text(v.caption, x, iy, F.body, C.soft, 560)
  end
  -- the per-layer check
  local cx = x + w - 270
  if d ~= 'lutnet' then
    if button('Check every layer on 100 images', cx, y + h - 150, 260, 34, S.status.connected and not S.busy and S.pending == 0) then
      S.busy = 'layers'; S.layers = nil; send{ op = 'layers', n = 100 }
    end
    local L = S.layers
    if S.busy == 'layers' then text('running ...', cx, y + h - 108, F.small, C.busy)
    elseif L and L.design == d then
      text(string.format('%s values compared with the reference model: %d differ', commas(L.values), L.differ), cx, y + h - 108, F.small,
           L.differ == 0 and C.good or C.bad, 260)
      for k, l in ipairs(L.layers) do text(string.format('%s: %s values', l.what, commas(l.values)), cx, y + h - 76 + (k - 1) * 16, F.small, C.soft) end
    end
  end
end

-- ---------------- tab: Measure ----------------
local VARIANT = { single = 'one image per run', dual = 'two images per run', stream = 'streaming' }
local function draw_tab_measure(x, y, w, h)
  local d = S.status.design
  text('Measure on the test set', x, y, F.head)
  local can = S.status.connected and d and not S.busy and S.pending == 0 and set ~= nil
  local n_all = set and set.n or 0
  text(set and (commas(n_all) .. ' test images are available. Every answer is compared with the label and with the Lua model of the network.')
       or 'No test images were found next to the program.', x, y + 28, F.small, C.soft)
  local bx = x
  local function run(label, n, variant)
    if button(label, bx, y + 56, 190, 34, can) then S.busy = 'bench'; S.progress = { done = 0, correct = 0, n = n }; send{ op = 'bench', n = n, variant = variant } end
    bx = bx + 200
  end
  run('1,000 images', math.min(1000, n_all), 'single')
  run('All images', n_all, 'single')
  if d == 'int8' then run('All, two per run', n_all, 'dual'); run('All, streaming', n_all, 'stream') end
  if S.busy == 'bench' and S.progress then
    local p = S.progress
    color(C.track); love.graphics.rectangle('fill', x, y + 104, 600, 10, 4, 4)
    color(C.accent); love.graphics.rectangle('fill', x, y + 104, 600 * (p.done or 0) / math.max(1, p.n or n_all), 10, 4, 4)
    text(string.format('%s images so far', commas(p.done or 0)), x + 612, y + 99, F.small, C.soft)
  end
  local ty = y + 140
  local cols = { 0, 100, 250, 330, 420, 570, 710 }
  for i, t in ipairs{ 'Design', 'Mode', 'Images', 'Correct', 'Same as Lua model', 'Clocks per image', 'Images per second' } do
    text(t, x + cols[i], ty, F.small, C.soft)
  end
  for k, b in ipairs(S.bench) do
    local yy = ty + 8 + k * 24
    local cells = { npu.bitstream(b.design, S.status.board), VARIANT[b.variant] or b.variant, commas(b.n), string.format('%.2f %%', 100 * b.correct / b.n),
                    string.format('%s of %s', commas(b.agree), commas(b.n)), commas(math.floor(b.clocks / b.n + 0.5)),
                    string.format('%s through the link', commas(math.floor(b.n / b.seconds + 0.5))) }
    for i, c in ipairs(cells) do text(c, x + cols[i], yy, F.body, (i == 5 and b.agree ~= b.n) and C.bad or C.ink) end
  end
  if #S.bench == 0 then text('No measurement yet.', x, ty + 32, F.body, C.soft) end
end

local function switch_theme()
  use_theme(theme == 'dark' and 'light' or 'dark')
  S.weights = {}                                     -- the pictures are drawn in the colours of the theme
end

function love.draw()
  local W, H = love.graphics.getDimensions()
  draw_board(16, 16, 300, H - 32)
  -- tabs
  local x0 = 340
  for i, t in ipairs(TABS) do
    if button(t, x0 + (i - 1) * 112, 16, 104, 34, true, S.tab == t) then S.tab = t end
  end
  if button(theme == 'dark' and 'Light' or 'Dark', W - 20 - 90, 16, 90, 34) then switch_theme() end
  local x, y, w, h = x0, 70, W - x0 - 20, H - 90
  if S.tab == 'Draw' then draw_tab_draw(x, y, w, h)
  elseif S.tab == 'Inside' then draw_tab_inside(x, y, w, h)
  elseif S.tab == 'Model' then draw_tab_model(x, y, w, h)
  else draw_tab_measure(x, y, w, h) end
  mouse.clicked = false

  if S.shot then S.shot() end        -- the tour, see the end of this file
end

-- ---------------- the tour: the window tested without a person in front of it ----------------
-- With ORRERY_TOUR=<folder> the program works through a script and leaves: every design is
-- written to the board, a test image is classified, the layers are checked, 1,000 images are
-- measured, and a picture of each tab goes into the folder. At the end a digit is drawn on the
-- pad by the script, and the theme is switched. A line "TOUR PASS" or "TOUR FAIL: ..." is
-- written to <folder>/tour.txt. ORRERY_THEME sets the theme it starts in.
-- ORRERY_TOUR_DESIGNS (for example "int8") limits the designs. The board ends on the INT8 design.
do
  local dir = os.getenv('ORRERY_TOUR')
  if dir then
    local report = {}
    local function note(s) report[#report + 1] = s end
    local function wait(pred, seconds, what)
      local t = 0
      while not pred() do
        t = t + coroutine.yield()
        if t > seconds then error('timeout: ' .. what, 0) end
      end
    end
    local function pause(seconds) local t = 0; while t < seconds do t = t + coroutine.yield() end end
    local function idle() return S.pending == 0 and not S.busy end
    local function picture(name)
      local done = false
      love.graphics.captureScreenshot(function(img)
        img:encode('png', name .. '.png')
        local f = io.open(dir .. '/' .. name .. '.png', 'wb')
        if f then f:write(love.filesystem.read(name .. '.png')); f:close() end
        done = true
      end)
      wait(function() return done end, 5, 'picture ' .. name)
    end
    local tour = coroutine.create(function()
      wait(function() return idle() and S.status.connected end, 10, 'a board')
      local list = {}
      for d in (os.getenv('ORRERY_TOUR_DESIGNS') or 'bnn cnn lutnet int8'):gmatch('%S+') do list[#list + 1] = d end
      for _, d in ipairs(list) do
        if S.status.design ~= d then
          S.busy = 'program'; send{ op = 'program', design = d }
          wait(function() return idle() and S.status.design == d end, 40, 'design ' .. d)
        end
        S.tab = 'Draw'; show_test_image(7)
        local tag = S.tag
        wait(function() return S.result and S.result.tag == tag end, 10, 'an answer from ' .. d)
        note(string.format('%s: test image 7 (label %d) -> %d in %d clocks', d, set.label(7), S.result.digit, S.result.clocks))
        if S.result.digit ~= set.label(7) then error(d .. ' gave the wrong digit for test image 7', 0) end
        picture(d .. '_draw')
        S.tab = 'Inside'; pause(0.7); picture(d .. '_inside')
        S.tab = 'Model'
        if d ~= 'lutnet' then
          S.busy = 'layers'; S.layers = nil; send{ op = 'layers', n = 20 }
          wait(function() return idle() and S.layers end, 60, 'the layer check of ' .. d)
          note(string.format('%s: %d layer values, %d differ', d, S.layers.values, S.layers.differ))
          if S.layers.differ ~= 0 then error(d .. ': layer values differ', 0) end
        end
        if d == 'lutnet' then
          S.lut_pick = { 1, 417 }; pause(0.2); picture(d .. '_model')
          S.lut_pick = { 2, 9 * (manifest('lutnet').group or 50) + 3 }; pause(0.2); picture(d .. '_model_layer2')
          S.lut_pick = nil
        else
          pause(0.2); picture(d .. '_model')
        end
        S.tab = 'Measure'
        local before = #S.bench
        S.busy = 'bench'; S.progress = { done = 0, n = 1000 }; send{ op = 'bench', n = 1000, variant = 'single' }
        wait(function() return idle() and S.bench[1] and S.bench[1].design == d and (#S.bench > before or before == 8) end, 60, 'the measurement of ' .. d)
        local b = S.bench[1]
        note(string.format('%s: %d of %d correct, %d identical to the Lua model, %.0f clocks per image', d, b.correct, b.n, b.agree, b.clocks / b.n))
        if b.agree ~= b.n then error(d .. ': the board and the Lua model disagree', 0) end
        pause(0.2); picture(d .. '_measure')
      end
      -- a digit drawn by hand, as far as a script can: two strokes of a seven
      S.tab = 'Draw'; clear_pad()
      love.graphics.setCanvas(pad.canvas); love.graphics.setColor(1, 1, 1, 1); love.graphics.setLineWidth(20)
      love.graphics.line(70, 70, 210, 70); love.graphics.line(210, 70, 130, 230)
      love.graphics.circle('fill', 70, 70, 10); love.graphics.circle('fill', 210, 70, 10); love.graphics.circle('fill', 130, 230, 10)
      love.graphics.setCanvas(); love.graphics.setLineWidth(1)
      pad.dirty, pad.empty, S.source = true, false, 'drawing'
      local tag = S.tag
      wait(function() return S.result and S.result.tag > tag end, 10, 'an answer to the drawing')
      note('drawn seven -> ' .. S.result.digit)
      if S.result.digit ~= 7 then error('the drawn seven was read as ' .. S.result.digit, 0) end
      picture('drawn')
      -- the right button: the bar of the seven, then the whole pad
      local function pad_ink()
        local data, n = pad.canvas:newImageData(), 0
        local w, h = data:getDimensions()
        for yy = 0, h - 1 do for xx = 0, w - 1 do local _, _, _, a = data:getPixel(xx, yy); if a > 0.1 then n = n + 1 end end end
        return n
      end
      local before, tag2 = pad_ink(), S.tag
      pad.last = nil; for xx = 50, 230, 10 do stroke(xx, 70, true) end; pad.last = nil
      wait(function() return S.tag > tag2 and S.result and S.result.tag == S.tag end, 10, 'an answer after erasing')
      local after = pad_ink()
      note(string.format('erased the bar of the seven: %d -> %d pixels of ink on the pad, read as %d', before, after, S.result.digit))
      if after >= before or after == 0 then error('erasing the bar did not remove part of the drawing', 0) end
      picture('erased')
      for yy = 0, 280, 20 do pad.last = nil; for xx = 0, 280, 20 do stroke(xx, yy, true) end end
      pad.last = nil
      wait(function() return not pad.dirty end, 5, 'the erased pad to be read')
      if pad_ink() ~= 0 or not pad.empty or S.result then error('the pad was erased, and ink or an answer remains', 0) end
      note('erased everything: no ink, no answer')
      -- the other theme, switched while the program runs
      S.tab = 'Model'; switch_theme(); pause(0.3); picture('model_' .. theme)
      note('switched to the ' .. theme .. ' theme')
    end)
    S.shot = function()
      if coroutine.status(tour) == 'dead' then return end
      local ok, err = coroutine.resume(tour, love.timer.getDelta())
      if coroutine.status(tour) == 'dead' then
        report[#report + 1] = ok and 'TOUR PASS' or ('TOUR FAIL: ' .. tostring(err))
        local f = io.open(dir .. '/tour.txt', 'w'); if f then f:write(table.concat(report, '\n'), '\n'); f:close() end
        love.event.quit(ok and 0 or 1)
      end
    end
  end
end
