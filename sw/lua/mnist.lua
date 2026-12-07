-- MNIST IDX loader (Torch DiskFile, big-endian headers).
--   local mnist = require 'mnist'
--   local X = mnist.images('train')      -- ByteTensor 60000 x 784
--   local y = mnist.labels('t10k', 100)  -- ByteTensor 100 (digits 0..9)
require 'torch'

local M = {}
-- repo root and dataset folder: set by tools/torch.lua (ORRERY_ROOT, ORRERY_MNIST)
M.root = (os.getenv('ORRERY_ROOT') or '.'):gsub('\\', '/')
M.dir  = (os.getenv('ORRERY_MNIST') or (M.root .. '/datasets/mnist')):gsub('\\', '/')

local files = {
  train = { 'train-images-idx3-ubyte', 'train-labels-idx1-ubyte' },
  t10k  = { 't10k-images-idx3-ubyte',  't10k-labels-idx1-ubyte' },
}

function M.images(split, n)
  local f = torch.DiskFile(M.dir .. '/' .. files[split][1], 'r'):binary():bigEndianEncoding()
  assert(f:readInt() == 2051, 'not an IDX image file')
  local count, h, w = f:readInt(), f:readInt(), f:readInt()
  n = math.min(n or count, count)
  local s = f:readByte(n * h * w)
  f:close()
  return torch.ByteTensor(s):view(n, h * w)
end

function M.labels(split, n)
  local f = torch.DiskFile(M.dir .. '/' .. files[split][2], 'r'):binary():bigEndianEncoding()
  assert(f:readInt() == 2049, 'not an IDX label file')
  local count = f:readInt()
  n = math.min(n or count, count)
  local s = f:readByte(n)
  f:close()
  return torch.ByteTensor(s)
end

-- The hardware input format: x_q = pixel >> 1 (0..127). Its float value is x_q * 2/255,
-- so training on exactly this input keeps the float and integer models consistent.
M.INPUT_SCALE = 2 / 255
function M.quantized_input(bytes)   -- ByteTensor N x 784 -> IntTensor 0..127
  return torch.floor(bytes:double() / 2):int()
end

return M
