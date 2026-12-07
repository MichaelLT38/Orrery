-- Lab 3: five numbers, all for the 100 images of activations.lua.
return {
  zero_percent_input  = 0,   -- inputs of the first layer that are zero, in percent of all of them, one decimal
  zero_percent_hidden = 0,   -- the same for the inputs of the second layer
  mean_clocks         = 0,   -- clocks per image with zero skipping, the mean, rounded to a whole number
  worst_clocks        = 0,   -- the largest number of clocks among the 100 images
  speedup             = 0,   -- 6610 divided by mean_clocks, one decimal
}
