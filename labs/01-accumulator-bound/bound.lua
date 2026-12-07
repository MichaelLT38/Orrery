-- Lab 1: the accumulator bound of a layer. Write the two functions.
--
-- A layer has n_in, n_out, w(o, i) and start(o): see README.md.
local M = {}

-- The inputs have magnitudes of at most X.
-- Returns B, bits:
--   B     the largest value, over the outputs of the layer, of |start| + X * (sum of |w|)
--   bits  the width of a two's-complement register that holds every value from -B to B
function M.proven(layer, X)
  error('M.proven is not written yet')
end

-- The inputs lie between 0 and X.
-- Returns lo, hi, bits:
--   lo    the smallest final sum that any output of the layer can have
--   hi    the largest
--   bits  the width of a two's-complement register that holds every value from lo to hi
function M.final_range(layer, X)
  error('M.final_range is not written yet')
end

return M
