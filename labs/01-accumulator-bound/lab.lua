-- The check of lab 1. tools/lab.lua runs it in a copy of this folder.
return {
  title = 'The accumulator bound of a layer',
  check = function(ctx)
    local M = ctx.load('bound.lua')
    local make_layer = ctx.load('layers.lua')
    local expected = ctx.load('expected.lua')
    for seed = 1, #expected.layers do
      local layer, X = make_layer(seed)
      local e = expected.layers[seed]
      local B, bits = M.proven(layer, X)
      if B ~= e.B or bits ~= e.bits then
        return false, string.format('M.proven, test layer %d (%d inputs, %d outputs, X = %d): got B = %s and %s bits, expected B = %d and %d bits',
          seed, layer.n_in, layer.n_out, X, tostring(B), tostring(bits), e.B, e.bits)
      end
      local lo, hi, rbits = M.final_range(layer, X)
      if lo ~= e.lo or hi ~= e.hi or rbits ~= e.rbits then
        return false, string.format('M.final_range, test layer %d (X = %d): got %s to %s and %s bits, expected %d to %d and %d bits',
          seed, X, tostring(lo), tostring(hi), tostring(rbits), e.lo, e.hi, e.rbits)
      end
    end
    local ok, message = ctx.check_answers()
    if not ok then return false, message end
    return true, string.format('%d test layers, %s', #expected.layers, message)
  end,
}
