-- Lab 3: the clocks of the perceptron's program when the fully connected engine skips the
-- inputs that are zero. As handed out, both functions count the engine as it is today.
local GROUP_OVERHEAD, LAYER_OVERHEAD, ARGMAX_CLOCKS = 19, 4, 12

-- One layer. `input` holds the n_in inputs of the layer, indexes from 0. `groups` is the number
-- of groups of eight outputs.
local function layer(input, n_in, groups)
  return groups * (n_in + GROUP_OVERHEAD) + LAYER_OVERHEAD
end

return {
  layer = layer,
  -- The program of the perceptron for one image: x holds the 784 inputs of the first layer and
  -- h the 64 inputs of the second.
  image = function(x, h) return layer(x, 784, 8) + layer(h, 64, 2) + ARGMAX_CLOCKS end,
}
