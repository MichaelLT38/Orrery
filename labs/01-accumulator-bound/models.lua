-- The layers of the exported INT8 models of this repository, in the form that bound.lua takes.
--
--   local models = dofile('models.lua')        (from the lab's folder)
--   local l1, l2 = models.perceptron('../..')  the two layers of model/mlp
--   local cv, fc = models.cnn('../..')         the convolution and the dense layer of model/cnn
--
-- The argument is the path of the repository. Weights are stored in rows of eight lanes
-- (the manual's chapter "The fully connected engine"): row = first row + group * n_in + input,
-- lane = output % 8.
local M = {}

local function slurp(path)
  local f = assert(io.open(path, 'rb'), 'cannot read ' .. path)
  local s = f:read('*a'); f:close()
  return s
end
local function manifest(dir)
  local m = {}
  for k, v in slurp(dir .. '/manifest.txt'):gmatch('([%w_]+)%s*=%s*([^\r\n]+)') do m[k] = tonumber(v) or v end
  return m
end
local function s8(b) return b >= 128 and b - 256 or b end
local function i32(s, k)
  local a, b, c, d = s:byte(4 * k + 1, 4 * k + 4)
  local v = ((d * 256 + c) * 256 + b) * 256 + a
  return v >= 2147483648 and v - 4294967296 or v
end

-- a fully connected layer stored in groups of eight outputs
local function dense(weights, params, n_in, n_out, first_row, first_param)
  return {
    n_in = n_in, n_out = n_out,
    w = function(o, i) return s8(weights:byte(8 * (first_row + math.floor(o / 8) * n_in + i) + o % 8 + 1)) end,
    start = function(o) return i32(params, first_param + o) end,
  }
end

function M.perceptron(root)
  local dir = root .. '/model/mlp'
  local m, w, p = manifest(dir), slurp(dir .. '/weights.bin'), slurp(dir .. '/params.bin')
  return dense(w, p, m.l1_n_in, m.l1_n_out, m.l1_w_base, m.l1_param_base),
         dense(w, p, m.l2_n_in, m.l2_n_out, m.l2_w_base, m.l2_param_base)
end

function M.cnn(root)
  local dir = root .. '/model/cnn'
  local m, w, p = manifest(dir), slurp(dir .. '/weights.bin'), slurp(dir .. '/params.bin')
  -- the convolution: nine taps per channel; row t, lane c holds weight t of channel c
  local conv = {
    n_in = 9, n_out = m.conv_channels,
    w = function(o, i) return s8(w:byte(8 * (m.w_conv + i) + o + 1)) end,
    start = function(o) return i32(p, m.p_conv + o) end,
  }
  return conv, dense(w, p, m.pooled, 10, m.w_fc, m.p_fc)
end

return M
