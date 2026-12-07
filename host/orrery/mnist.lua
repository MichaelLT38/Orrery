-- The MNIST test set, read from the standard IDX files without any library.
--   images file: 16-byte header, then 10,000 images of 28 x 28 bytes (0 = background, 255 = ink)
--   labels file:  8-byte header, then 10,000 bytes (the digit)
local ffi = require 'ffi'
local M = {}

M.IMAGE_BYTES = 784

-- Folder with the IDX files: ORRERY_MNIST, or <root>/datasets/mnist.
function M.dir(root)
  return os.getenv('ORRERY_MNIST') or (root .. '/datasets/mnist')
end

local function slurp(path)
  local f = io.open(path, 'rb')
  if not f then return nil end
  local s = f:read('*a'); f:close()
  return s
end

-- Returns { n, images, labels, image(i), label(i) } with i counted from 0.
function M.test_set(root)
  local d = M.dir(root)
  local img, lab = slurp(d .. '/t10k-images-idx3-ubyte'), slurp(d .. '/t10k-labels-idx1-ubyte')
  if not img or not lab then
    error('MNIST not found in ' .. d .. '. Download it (luajit tools/get_mnist.lua) or set ORRERY_MNIST to its folder.', 0)
  end
  local n = #lab - 8
  if #img ~= 16 + n * M.IMAGE_BYTES then error('the MNIST image and label files do not match', 0) end
  local set = { n = n, images = img, labels = lab }
  set.pixels = ffi.cast('const uint8_t*', img) + 16        -- valid while set.images is alive
  function set.image(i) return img:sub(17 + i * M.IMAGE_BYTES, 16 + (i + 1) * M.IMAGE_BYTES) end
  function set.label(i) return lab:byte(9 + i) end
  return set
end

return M
