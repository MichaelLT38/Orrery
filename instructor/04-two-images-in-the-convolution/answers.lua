-- Lab 4, the answers.
return {
  period_one_requantizer = 16,
  utilisation_one_requantizer = 56,        -- 9 / 16 = 56.25 %
  speedup_one_requantizer = 1.25,          -- two images in 16 clocks against one in 10
  period_two_requantizers = 10,            -- both sums of an element leave in the clock of its start
  speedup_two_requantizers = 2,
  accumulator_flipflops = 368,             -- 16 accumulators of 23 bits
  row_buffer_bits = 2048,                  -- 2 x 16 columns x 8 channels x 8 bits
}
