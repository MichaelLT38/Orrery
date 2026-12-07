-- Lab 4: the schedule of the convolution engine. As handed out, this is the schedule of the
-- present engine, the assignment of clocks in the manual's section "Mapping the convolution
-- onto space and time", which handles one image. Change it into a
-- schedule for two images.
--
--   p      output position, from 0
--   t      tap, 0 to 8
--   c      processing element, 0 to 7
--   image  1 or 2
local S = {}

-- clocks from one position to the next
S.period = 10

-- the clock in which element c is given tap t of position p (for both images)
function S.tap_clock(p, t, c)
  return 10 * p + t + c
end

-- the clock in which the sum of `image` of element c for position p is handed to the requantizer
function S.handoff_clock(p, c, image)
  return 10 * (p + 1) + c
end

return S
