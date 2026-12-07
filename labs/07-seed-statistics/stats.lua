-- Lab 7: statistics of a seed sweep. Write the four functions. A list is a Lua array of numbers.
local M = {}

-- the mean of a list
function M.mean(list)
  error('M.mean is not written yet')
end

-- the standard deviation of a list, with n - 1 in the denominator
function M.std(list)
  error('M.std is not written yet')
end

-- Welch's statistic for the change from list a to list b. Returns t, se:
--   se  the standard error of the difference of the two means
--   t   (mean of b - mean of a) / se
function M.welch(a, b)
  error('M.welch is not written yet')
end

-- the smallest number of seeds per version with which a difference delta between two versions
-- exceeds 2.1 standard errors, if both versions have the standard deviation s
function M.seeds_needed(s, delta)
  error('M.seeds_needed is not written yet')
end

return M
