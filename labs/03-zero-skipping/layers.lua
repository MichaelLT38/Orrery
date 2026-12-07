-- The test layers of lab 3: layer k of the check is made from seed k, always in the same way.
-- Returns the inputs of the layer (indexes from 0), their number and the number of groups.
return function(seed)
  local s = (seed * 2654435761) % 4294967296
  local function rnd(n) s = (s * 69069 + 1) % 4294967296; return math.floor(s / 65536) % n end
  local n_in, groups, keep = 1 + rnd(1024), 1 + rnd(16), rnd(5)      -- keep: 0 no input is kept, 4 most are
  local v = {}
  for i = 0, n_in - 1 do v[i] = (rnd(5) < keep) and (1 + rnd(127)) or 0 end
  return v, n_in, groups
end
