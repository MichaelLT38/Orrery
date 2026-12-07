-- Lab 4, a solution.
--
-- An element holds two sums, and the requantizer takes one per clock. Both sums of an element
-- must be handed over by the clock of the element's next start, and the earliest moment is two
-- clocks after the last tap. So an element hands over in the clock before its start and in the
-- clock of its start, and its last tap is three clocks before the start: nine taps and two
-- free clocks, a period of at least 11 for one element.
--
-- Eight elements need 16 different clocks per position, so the period is at least 16, and the
-- elements are two clocks apart so that their pairs of hand-off clocks do not meet.
local S = {}

S.period = 16

function S.tap_clock(p, t, c)
  return 16 * p + t + 2 * c
end

function S.handoff_clock(p, c, image)
  local start = 16 * (p + 1) + 2 * c          -- the first tap of the next position
  return image == 1 and start - 1 or start
end

return S
