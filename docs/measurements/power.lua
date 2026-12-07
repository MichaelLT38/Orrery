-- Power estimates, written by tools/power.tcl from the routed designs. Do not edit by hand.
-- Milliwatts. static + dynamic = total. Typical process, 25 C, 24 MHz.
return {
  npu = { static_mw = 1.360, dynamic_mw = 6.006, af_percent = 2.673, af_clocks = 364, activity = "activity factor 2.673 %, measured over 364 clocks of one program run in the post-route simulation",
    dynamic = { logic = 4.727, clocks = 0.191, io = 0.817, block_ram = 0.139, dsp = 0.114, spram = 0.005 } },
  npu_bnn = { static_mw = 1.326, dynamic_mw = 7.944, af_percent = 4.649, af_clocks = 284, activity = "activity factor 4.649 %, measured over 284 clocks of one program run in the post-route simulation",
    dynamic = { logic = 6.388, clocks = 0.297, io = 0.940, block_ram = 0.288, dsp = 0.000, spram = 0.009 } },
  npu_cnn = { static_mw = 1.428, dynamic_mw = 14.437, af_percent = 6.660, af_clocks = 745, activity = "activity factor 6.660 %, measured over 745 clocks of one program run in the post-route simulation",
    dynamic = { logic = 11.902, clocks = 0.430, io = 1.347, block_ram = 0.429, dsp = 0.284, spram = 0.014 } },
  lutnet_hw = { static_mw = 1.157, dynamic_mw = 0.570, af_percent = 0.248, af_clocks = 158, activity = "activity factor 0.248 %, measured over 158 clocks of one program run in the post-route simulation",
    dynamic = { logic = 0.507, clocks = 0.014, io = 0.046, block_ram = 0.001, dsp = 0.000, spram = 0.000 } },
  note = "Estimate by Radiant's power calculator from the routed netlist: typical process, 25 C, clock 24 MHz. The activity factor is how often a flip-flop output changes, as a percentage of the clock. It is measured in the post-route simulation of each design during one program run with random input data (tools/activity.lua), and applied to the whole design. The measured window is the program's run time rounded up to whole SPI bytes of 64 clocks, because the PC keeps its clock running while the chip computes. The programs in those simulations are small networks of the same kind as the MNIST models (tb/post), so the activity is that of the engines at work on random data. Energy per image is total power times the computing time; the time the link needs to deliver an image is not included. Not compared with a measurement.",
}
