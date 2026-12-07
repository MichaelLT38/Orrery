-- Lab 4: fill in the numbers.
return {
  -- with one requantizer: the shortest period, in clocks per position
  period_one_requantizer = 0,
  -- the utilisation of that schedule in per cent, rounded to a whole number: clocks with a tap
  -- per period
  utilisation_one_requantizer = 0,
  -- images per second with that schedule, divided by images per second of the present engine
  -- (10 clocks per position, one image), rounded to two decimals
  speedup_one_requantizer = 0,
  -- with two requantizers, one per image: the shortest period
  period_two_requantizers = 0,
  -- and its speed-up over the present engine
  speedup_two_requantizers = 0,
  -- flip-flops of the 16 accumulators in logic cells, if each has the width that the
  -- convolutional network of the manual needs (the table of accumulator widths in the chapter
  -- "Convolution in integers")
  accumulator_flipflops = 0,
  -- bits of the row buffers for the pooling of two images, each as large as the present one
  row_buffer_bits = 0,
}
