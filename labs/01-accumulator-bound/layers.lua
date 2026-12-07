-- The test layers of lab 1: layer k of the check is made from seed k, always in the same way.
-- Returns the layer and the largest magnitude X of its inputs.
return function(seed)
  local s = seed
  local function rnd(n) s = (s * 69069 + 1) % 4294967296; return math.floor(s / 65536) % n end
  local n_in, n_out = 8 + rnd(600), 1 + rnd(24)
  local kind = seed % 3                      -- 0 dense, 1 mostly zeros, 2 one sign per output
  local w, st = {}, {}
  for o = 0, n_out - 1 do
    w[o] = {}
    for i = 0, n_in - 1 do
      local v = rnd(255) - 127
      if kind == 1 and rnd(4) ~= 0 then v = 0 end
      if kind == 2 then v = math.abs(v) * ((o % 2 == 0) and 1 or -1) end
      w[o][i] = v
    end
    st[o] = rnd(65536) - 32768
  end
  local layer = { n_in = n_in, n_out = n_out, w = function(o, i) return w[o][i] end, start = function(o) return st[o] end }
  return layer, (seed % 2 == 0) and 127 or 128
end
