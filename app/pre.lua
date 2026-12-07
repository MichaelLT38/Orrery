-- From a drawing to the image the network expects.
--
-- The MNIST digits were prepared in a fixed way: each digit was scaled to fit a box of 20 x 20
-- pixels, and then placed in a 28 x 28 image with its centre of mass in the middle. A network
-- trained on them needs a drawing prepared the same way, or its accuracy drops sharply.
--
--   pre.digit(imagedata)   ->   784 bytes, row by row, 0 = background, 255 = ink
--
-- `imagedata` is a LÖVE ImageData of the drawing pad: white ink on a transparent background.
local ffi = require 'ffi'
local M = {}

M.BOX, M.SIZE = 20, 28

function M.digit(data)
  local w, h = data:getDimensions()
  local px = ffi.cast('const uint8_t*', data:getFFIPointer())          -- RGBA, 8 bits each
  local function ink(x, y) return px[4 * (y * w + x) + 3] end          -- alpha = how much ink

  -- bounding box of the ink
  local x0, y0, x1, y1 = w, h, -1, -1
  for y = 0, h - 1 do
    for x = 0, w - 1 do
      if ink(x, y) > 24 then
        if x < x0 then x0 = x end; if x > x1 then x1 = x end
        if y < y0 then y0 = y end; if y > y1 then y1 = y end
      end
    end
  end
  local out = ffi.new('uint8_t[784]')
  if x1 < 0 then return ffi.string(out, 784), true end                  -- nothing drawn

  -- scale so that the longer side becomes 20 pixels: each target pixel is the mean of its source area
  local bw, bh = x1 - x0 + 1, y1 - y0 + 1
  local scale = M.BOX / math.max(bw, bh)
  local tw, th = math.max(1, math.floor(bw * scale + 0.5)), math.max(1, math.floor(bh * scale + 0.5))
  local small = {}
  local sum, mx, my = 0, 0, 0
  for ty = 0, th - 1 do
    local sy0, sy1 = y0 + math.floor(ty * bh / th), y0 + math.max(math.floor(ty * bh / th), math.ceil((ty + 1) * bh / th) - 1)
    for tx = 0, tw - 1 do
      local sx0, sx1 = x0 + math.floor(tx * bw / tw), x0 + math.max(math.floor(tx * bw / tw), math.ceil((tx + 1) * bw / tw) - 1)
      local acc, n = 0, 0
      for sy = sy0, math.min(sy1, y1) do
        for sx = sx0, math.min(sx1, x1) do acc = acc + ink(sx, sy); n = n + 1 end
      end
      local v = n > 0 and acc / n or 0
      small[ty * tw + tx] = v
      sum, mx, my = sum + v, mx + v * (tx + 0.5), my + v * (ty + 0.5)
    end
  end

  -- place it with the centre of mass at the centre of the 28 x 28 image, kept inside the image
  local cx, cy = mx / sum, my / sum
  local ox = math.floor(M.SIZE / 2 - cx + 0.5)
  local oy = math.floor(M.SIZE / 2 - cy + 0.5)
  ox = math.max(0, math.min(M.SIZE - tw, ox))
  oy = math.max(0, math.min(M.SIZE - th, oy))
  for ty = 0, th - 1 do
    for tx = 0, tw - 1 do
      out[(oy + ty) * M.SIZE + ox + tx] = math.min(255, math.floor(small[ty * tw + tx] + 0.5))
    end
  end
  return ffi.string(out, 784), false
end

return M
