-- The check of lab 4: a schedule for two images against the six rules of the handout.
local POSITIONS, TAPS, ELEMENTS, LIMIT = 6, 9, 8, 16

local function check_schedule(S)
  local P = S.period
  if type(P) ~= 'number' or P ~= math.floor(P) or P < 1 then return false, 'the period must be a whole number of clocks' end
  local function tap(p, t, c) return S.tap_clock(p, t, c) end
  -- the period, and rule 6: a fixed distance between neighbouring elements
  local skew = tap(0, 0, 1) - tap(0, 0, 0)
  if skew < 0 or skew ~= math.floor(skew) then return false, 'rule 6: element 1 must see a tap a whole number of clocks after element 0, or in the same clock' end
  for p = 0, POSITIONS - 1 do for t = 0, TAPS - 1 do for c = 0, ELEMENTS - 1 do
    if tap(p + 1, t, c) - tap(p, t, c) ~= P then
      return false, string.format('tap %d of element %d: positions %d and %d are %d clocks apart, and the period is %d', t, c, p, p + 1, tap(p + 1, t, c) - tap(p, t, c), P)
    end
    if c > 0 and tap(p, t, c) - tap(p, t, c - 1) ~= skew then
      return false, string.format('rule 6: tap %d of position %d reaches element %d %d clocks after element %d, and elsewhere the distance is %d', t, p, c, tap(p, t, c) - tap(p, t, c - 1), c - 1, skew)
    end
  end end end
  -- rule 1: one tap per clock and element
  for c = 0, ELEMENTS - 1 do
    local used = {}
    for p = 0, POSITIONS do for t = 0, TAPS - 1 do
      local k = tap(p, t, c)
      if used[k] then return false, string.format('rule 1: element %d is given two taps in clock %d', c, k) end
      used[k] = true
    end end
    -- rules 2 and 3: the start is the first tap of the next position, and the clock before it is free
    for p = 0, POSITIONS - 1 do
      local start = tap(p + 1, 0, c)
      if used[start - 1] then return false, string.format('rule 3: element %d is given a tap in clock %d, the clock before it starts its next sums', c, start - 1) end
      for t = 0, TAPS - 1 do
        if tap(p, t, c) >= start then return false, string.format('rule 2: tap %d of position %d reaches element %d in clock %d, after the start of the next position in clock %d', t, p, c, tap(p, t, c), start) end
      end
    end
  end
  -- rules 4 and 5: the hand-offs
  local taken = {}
  for p = 0, POSITIONS - 1 do for c = 0, ELEMENTS - 1 do
    local last, start = 0, tap(p + 1, 0, c)
    for t = 0, TAPS - 1 do last = math.max(last, tap(p, t, c)) end
    for image = 1, 2 do
      local h = S.handoff_clock(p, c, image)
      if h < last + 2 then return false, string.format('rule 4: the sum of image %d of element %d, position %d, is handed over in clock %d, less than two clocks after its last tap in clock %d', image, c, p, h, last) end
      if h > start then return false, string.format('rule 4: the sum of image %d of element %d, position %d, is handed over in clock %d, after the start in clock %d has cleared it', image, c, p, h, start) end
      if taken[h] then return false, string.format('rule 5: two sums are handed over in clock %d (%s, and image %d of element %d, position %d)', h, taken[h], image, c, p) end
      taken[h] = string.format('image %d of element %d, position %d', image, c, p)
    end
  end end
  if P > LIMIT then return false, string.format('the schedule keeps the rules with a period of %d clocks; a shorter one exists', P) end
  return true, string.format('a period of %d clocks, elements %d clock(s) apart', P, skew)
end

return {
  title = 'Two images in the convolution engine',
  check = function(ctx)
    local ok, message = check_schedule(ctx.load('schedule.lua'))
    if not ok then return false, message end
    local ok2, message2 = ctx.check_answers()
    if not ok2 then return false, message2 end
    return true, message .. '; ' .. message2
  end,
}
