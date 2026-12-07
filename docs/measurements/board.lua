-- Board measurements, written by: luajit host/cli.lua board-test --record docs/measurements/board.lua
-- clocks: on-chip clock count summed over the images; seconds: wall time on the PC, link included.
-- eng_busy: clocks with an engine running; eng_issue: clocks in which the processing elements were given
-- operands (both from the chip's counters; 0 where a design has no such counter). sck_mhz: the SPI clock
-- of a UPduino (a Fomu links through USB).
return {
  date = "2026-12-01",
  board = "upduino",
  sck_mhz = 5.0,
  checks = { passed = 20, total = 20 },
  runs = {
    { design = "npu_bnn", variant = "single", images = 10000, identical = 10000, correct = 9548, clocks = 34240000, seconds = 5.006, eng_busy = 33780000, eng_issue = 0 },
    { design = "npu_cnn", variant = "single", images = 10000, identical = 10000, correct = 9667, clocks = 96150000, seconds = 20.155, eng_busy = 95550000, eng_issue = 87880000 },
    { design = "lutnet", variant = "single", images = 10000, identical = 10000, correct = 9429, clocks = 80000, seconds = 2.127, eng_busy = 0, eng_issue = 0 },
    { design = "npu", variant = "single", images = 10000, identical = 10000, correct = 9758, clocks = 66700000, seconds = 18.648, eng_busy = 66100000, eng_issue = 64000000 },
    { design = "npu", variant = "dual", images = 10000, identical = 10000, correct = 9758, clocks = 33880000, seconds = 16.875, eng_busy = 33510000, eng_issue = 32000000 },
    { design = "npu", variant = "acc16", images = 10000, identical = 10000, correct = 1274, clocks = 33880000, seconds = 16.880, eng_busy = 33510000, eng_issue = 32000000 },
    { design = "npu", variant = "stream", images = 10000, identical = 10000, correct = 9758, clocks = 66700000, seconds = 15.094, eng_busy = 66100000, eng_issue = 64000000 },
  },
  layers = {
    { design = "npu_bnn", images = 200, values = 8400, differ = 0 },
    { design = "npu_cnn", images = 200, values = 274400, differ = 0 },
    { design = "npu", images = 200, values = 29600, differ = 0 },
  },
}
