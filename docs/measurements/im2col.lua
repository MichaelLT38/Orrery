-- The conv layer of the CNN two ways, measured on the board by: luajit host/cli.lua im2col --record docs/measurements/im2col.lua
-- conv_clocks: engine clocks of the layer on the conv engine. patch_clocks: engine clocks of one 3x3
-- window as a 9-input layer on the MATVEC engine. The other figures are derived from these two.
return {
  date = "2026-11-27",
  positions = 676,
  conv_clocks = 6797,
  patch_clocks = 32,
  im2col_clocks = 21632,
  weight_reads_conv = 9,
  weight_reads_im2col = 6084,
  copy_bytes = 6084,
}
