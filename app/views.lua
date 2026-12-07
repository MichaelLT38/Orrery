-- Pictures of what a model has learned, built from the model files (no board needed).
--
--   views.weights(design, dir, man, theme)   ->  { image, caption }, or for the LUT network
--                                                { lut = { tables1, reads1, fanout, tables2, model, ... } }
--   views.effect(table, i)                    the effect of input i of a truth table (below)
--   views.square(model, k)                    the 5 x 5 square of layer-1 neuron k: its top-left pixel
--
-- INT8 MLP   64 tiles of 28 x 28: the first-layer weights of each hidden neuron, laid over the image
-- CNN        the eight 3 x 3 kernels, and below them, for each digit and channel, the 13 x 13
--            weights of the fully connected layer over the pooled map
-- BNN        256 tiles of 28 x 28: the binary first-layer weights of each hidden neuron
-- LUT net    the truth tables as they are stored (1,024 + 500 on the UPduino, 640 + 320 on the
--            Fomu); what each first-layer neuron reads;
--            how many first-layer neurons read each pixel
-- Colour: red is positive, blue is negative, the background colour is zero. Each tile is scaled
-- to its own largest weight. `theme` holds the colours of the window (main.lua).
local ffi = require 'ffi'
local bit = require 'bit'
local M = {}

local function slurp(path)
  local f = assert(io.open(path, 'rb'), 'cannot read ' .. path)
  local s = f:read('*a'); f:close()
  return s
end
local function mix(a, b, t) return a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t end

-- an ImageData of tiles with one empty pixel between them
local function sheet(theme, cols, rows, tw, th)
  local data = love.image.newImageData(cols * (tw + 1) - 1, rows * (th + 1) - 1)
  local bg = theme.sheet
  data:mapPixel(function() return bg[1], bg[2], bg[3], 1 end)
  return data, function(col, row, x, y, r, g, b) data:setPixel(col * (tw + 1) + x, row * (th + 1) + y, r, g, b, 1) end
end
local function diverging(theme, v)       -- v in -1..1
  if v >= 0 then return mix(theme.zero, theme.pos, math.min(v, 1)) end
  return mix(theme.zero, theme.neg, math.min(-v, 1))
end
local function image(data)
  local img = love.graphics.newImage(data)
  img:setFilter('nearest', 'nearest')
  return img
end

local function int8(dir, man, theme)
  local raw = slurp(dir .. '/weights.bin')
  local w = ffi.cast('const int8_t*', raw)
  local data, put = sheet(theme, 8, 8, 28, 28)
  for n = 0, man.l1_n_out - 1 do
    local g, lane = math.floor(n / 8), n % 8
    local base = 8 * (man.l1_w_base + g * man.l1_n_in) + lane
    local peak = 1
    for i = 0, 783 do peak = math.max(peak, math.abs(w[base + 8 * i])) end
    for i = 0, 783 do put(n % 8, math.floor(n / 8), i % 28, math.floor(i / 28), diverging(theme, w[base + 8 * i] / peak)) end
  end
  return { image = image(data), keep = raw,
           caption = 'First layer: the 784 weights of each of the 64 hidden neurons, laid over the 28 x 28 image.' }
end

local function cnn(dir, man, theme)
  local raw = slurp(dir .. '/weights.bin')
  local w = ffi.cast('const int8_t*', raw)
  -- row 0: the eight kernels, drawn 4 pixels per weight; rows 1..10: one digit each, eight channels of 13 x 13
  local data, put = sheet(theme, 8, 11, 13, 13)
  for c = 0, 7 do
    local peak = 1
    for t = 0, 8 do peak = math.max(peak, math.abs(w[8 * (man.w_conv + t) + c])) end
    for y = 0, 11 do
      for x = 0, 11 do
        local t = math.floor(y / 4) * 3 + math.floor(x / 4)
        put(c, 0, x, y, diverging(theme, w[8 * (man.w_conv + t) + c] / peak))
      end
    end
  end
  for o = 0, 9 do
    local g, lane = math.floor(o / 8), o % 8
    for c = 0, 7 do
      local peak = 1
      for p = 0, 168 do peak = math.max(peak, math.abs(w[8 * (man.w_fc + g * man.pooled + p * 8 + c) + lane])) end
      for p = 0, 168 do put(c, 1 + o, p % 13, math.floor(p / 13), diverging(theme, w[8 * (man.w_fc + g * man.pooled + p * 8 + c) + lane] / peak)) end
    end
  end
  return { image = image(data), keep = raw,
           caption = 'Top row: the eight 3 x 3 kernels. Below: for each digit 0 to 9 (rows) and each channel (columns), ' ..
                     'the weights of the fully connected layer over the 13 x 13 pooled map.' }
end

local function bnn(dir, man, theme)
  local raw = slurp(dir .. '/weights.bin')
  local w = ffi.cast('const uint8_t*', raw)
  local data, put = sheet(theme, 16, 16, 28, 28)
  for n = 0, man.n_hidden - 1 do
    for i = 0, 783 do
      local byte = w[8 * (n * man.rows1 + math.floor(i / 64)) + math.floor((i % 64) / 8)]
      local one = bit.band(bit.rshift(byte, i % 8), 1) == 1
      if one then put(n % 16, math.floor(n / 16), i % 28, math.floor(i / 28), 0.80, 0.25, 0.22)
      else put(n % 16, math.floor(n / 16), i % 28, math.floor(i / 28), 0.25, 0.38, 0.75) end
    end
  end
  return { image = image(data), keep = raw,
           caption = 'First layer: the 784 binary weights of each of the 256 hidden neurons. Red is +1, blue is -1.' }
end

-- ---------------- the LUT network ----------------
-- The tables and the wiring come from the generated SystemVerilog, read by the Lua reference
-- model (orrery/refmodel.lua). A table is addressed by its four inputs, the first input being the
-- most significant bit of the address.
local function entry(t, a) return bit.band(bit.rshift(t, a), 1) end

-- Input i of a table (0 = most significant): the change of the output when that input alone goes
-- from 0 to 1, averaged over the eight settings of the other three. -1 to 1. Written with outputs
-- and inputs of -1 and +1, this is the derivative of the table's multilinear extension at the
-- centre of its inputs (the manual's chapter "Networks of lookup tables").
local function effect(t, i)
  local w, sum = 2 ^ (3 - i), 0
  for a = 0, 15 do
    if bit.band(a, w) == 0 then sum = sum + entry(t, a + w) - entry(t, a) end
  end
  return sum / 8
end
M.effect = effect
local function square(m, k)
  local y0, x0 = 99, 99
  for i = 0, 3 do local p = m.i1[4 * k + i]; y0, x0 = math.min(y0, math.floor(p / 28)), math.min(x0, p % 28) end
  return y0, x0
end
M.square = square

local function lutnet(dir, man, theme)
  local ref = require 'orrery.refmodel'
  local m = ref.load('lutnet', dir)
  local N1, N2, G = man.n1, man.n2, man.group
  local cols1 = 32                                          -- rows of 32 tiles: 32 rows of 1,024, or 20 of 640

  -- the tables as stored: entry a at row a // 4, column a % 4, the colour of a one is strong
  local function tables(n, cols, rows, tab, col_row)
    local data, put = sheet(theme, cols, rows, 4, 4)
    for k = 0, n - 1 do
      local c, r = col_row(k)
      for a = 0, 15 do
        local on = entry(tab[k], a) == 1
        put(c, r, a % 4, math.floor(a / 4), (on and theme.bit_on or theme.bit_off)[1], (on and theme.bit_on or theme.bit_off)[2],
            (on and theme.bit_on or theme.bit_off)[3])
      end
    end
    return image(data)
  end
  local tables1 = tables(N1, cols1, math.ceil(N1 / cols1), m.t1, function(k) return k % cols1, math.floor(k / cols1) end)
  local tables2 = tables(N2, G, 10, m.t2, function(k) return k % G, math.floor(k / G) end)

  -- what each first-layer neuron reads: its four pixels in a 5 x 5 square, coloured by their
  -- effect, each square scaled to its strongest input; the pixels it does not read are grey
  local data, put = sheet(theme, cols1, math.ceil(N1 / cols1), 5, 5)
  local fan, no_single = {}, 0
  for p = 0, 783 do fan[p] = 0 end
  local grey = theme.track
  for k = 0, N1 - 1 do
    local c, r = k % cols1, math.floor(k / cols1)
    local y0, x0 = square(m, k)
    for y = 0, 4 do for x = 0, 4 do put(c, r, x, y, grey[1], grey[2], grey[3]) end end
    local e, peak = {}, 0
    for i = 0, 3 do e[i] = effect(m.t1[k], i); peak = math.max(peak, math.abs(e[i])) end
    for i = 0, 3 do
      local p = m.i1[4 * k + i]
      fan[p] = fan[p] + 1
      local x, y = p % 28 - x0, math.floor(p / 28) - y0
      if x <= 4 and y <= 4 then put(c, r, x, y, diverging(theme, peak > 0 and e[i] / peak or 0)) end   -- the training script keeps them inside
    end
    if peak == 0 and m.t1[k] ~= 0 and m.t1[k] ~= 0xFFFF then no_single = no_single + 1 end
  end
  local reads1 = image(data)

  -- how many first-layer neurons read each pixel
  local most = 0
  for p = 0, 783 do most = math.max(most, fan[p]) end
  local fdata = love.image.newImageData(28, 28)
  for p = 0, 783 do
    local r, g, b = mix(theme.zero, theme.ramp, fan[p] / most)
    if fan[p] == 0 then r, g, b = theme.sheet[1], theme.sheet[2], theme.sheet[3] end
    fdata:setPixel(p % 28, math.floor(p / 28), r, g, b, 1)
  end
  local unread = 0
  for p = 0, 783 do if fan[p] == 0 then unread = unread + 1 end end

  return { caption = '',
           lut = { tables1 = tables1, reads1 = reads1, fanout = image(fdata), tables2 = tables2,
                   model = m, n1 = N1, n2 = N2, group = G, most_reads = most, unread = unread, no_single = no_single } }
end

-- dir: the folder of the model, which depends on the board (npu.model)
function M.weights(design, dir, man, theme)
  if design == 'int8' then return int8(dir, man, theme) end
  if design == 'cnn' then return cnn(dir, man, theme) end
  if design == 'bnn' then return bnn(dir, man, theme) end
  if design == 'lutnet' then return lutnet(dir, man, theme) end
  return { caption = 'No pictures for this design.' }
end

return M
