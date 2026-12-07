-- Lab 3, a solution: the clocks of the perceptron's program when the fully connected engine skips
-- the inputs that are zero.
local GROUP_OVERHEAD, LAYER_OVERHEAD, ARGMAX_CLOCKS = 19, 4, 12

-- One layer. Every group of eight outputs reads the flags of the inputs, one row of 64 per clock,
-- and then one input per clock for the inputs that are not zero.
local function layer(input, n_in, groups)
  local nonzero = 0
  for i = 0, n_in - 1 do if input[i] ~= 0 then nonzero = nonzero + 1 end end
  local rows = math.ceil(n_in / 64)
  return groups * (rows + nonzero + GROUP_OVERHEAD) + LAYER_OVERHEAD
end

return {
  layer = layer,
  -- The program of the perceptron: 784 inputs to 64 outputs, 64 inputs to 10 outputs, ARGMAX.
  image = function(x, h) return layer(x, 784, 8) + layer(h, 64, 2) + ARGMAX_CLOCKS end,
}
