-- Checks the hardware requantization rule (docs/spec/v2-contract.md, section 5) two ways:
--   y = sat8( arshift(acc + bias + 2^(s-1), s) )      (Torch arshift, exact)
--   y = sat8( floor((acc + bias + 2^(s-1)) / 2^s) )   (the old double workaround)
-- over random accumulators at every s in 1..31, plus edge values. Prints PASS/FAIL.
require 'torch'
assert(torch.arshift, 'this Torch build has no arshift (need >= 6756a91)')
torch.manualSeed(7)

local bad = 0
for s = 1, 31 do
  local acc = torch.IntTensor(20000):random(-(2^28), 2^28)
  acc[1] = -(2^28); acc[2] = 2^28; acc[3] = 0; acc[4] = -1; acc[5] = 1
  local t  = acc + 2^(s - 1)
  local a  = torch.arshift(t, s)
  local f  = torch.floor(t:double() / 2^s):int()
  local n  = a:ne(f):sum()
  if n ~= 0 then bad = bad + n; print(string.format('s=%2d: %d mismatches', s, n)) end
end
-- arshift rounds toward -inf on negatives (not toward zero like div)
assert(torch.arshift(torch.IntTensor{-5, -4, -1, 0, 3, 5}, 1):equal(torch.IntTensor{-3, -2, -1, 0, 1, 2}))
-- out-of-range shift amounts are errors now, not UB
assert(not pcall(torch.arshift, torch.IntTensor{1}, 32))
assert(not pcall(torch.arshift, torch.IntTensor{1}, -1))
print(bad == 0 and 'CHECK_REQUANT PASS (arshift == floor workaround for s = 1..31)' or ('CHECK_REQUANT FAIL: ' .. bad))
