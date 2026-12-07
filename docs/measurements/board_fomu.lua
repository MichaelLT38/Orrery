-- Board measurements, written by: luajit host/cli.lua board-test --record docs/measurements/board_fomu.lua
-- clocks: on-chip clock count summed over the images; seconds: wall time on the PC, link included.
-- eng_busy: clocks with an engine running; eng_issue: clocks in which the processing elements were given
-- operands (both from the chip's counters; 0 where a design has no such counter). sck_mhz: the SPI clock
-- of a UPduino (a Fomu links through USB).
return {
  date = "2026-12-01",
  board = "fomu",
  checks = { passed = 18, total = 18 },
  runs = {
    { design = "fomu_bnn", variant = "single", images = 10000, identical = 10000, correct = 9548, clocks = 34240000, seconds = 6.038, eng_busy = 33780000, eng_issue = 0 },
    { design = "fomu_cnn", variant = "single", images = 10000, identical = 10000, correct = 9667, clocks = 96150000, seconds = 30.142, eng_busy = 95550000, eng_issue = 87880000 },
    { design = "fomu_lutnet", variant = "single", images = 10000, identical = 10000, correct = 9247, clocks = 80000, seconds = 3.991, eng_busy = 0, eng_issue = 0 },
    { design = "fomu_npu", variant = "single", images = 10000, identical = 10000, correct = 9758, clocks = 66700000, seconds = 28.803, eng_busy = 66100000, eng_issue = 64000000 },
    { design = "fomu_npu", variant = "dual", images = 10000, identical = 10000, correct = 9758, clocks = 33880000, seconds = 26.872, eng_busy = 33510000, eng_issue = 32000000 },
    { design = "fomu_npu", variant = "acc16", images = 10000, identical = 10000, correct = 1274, clocks = 33880000, seconds = 26.847, eng_busy = 33510000, eng_issue = 32000000 },
    { design = "fomu_npu", variant = "stream", images = 10000, identical = 10000, correct = 9758, clocks = 66700000, seconds = 25.741, eng_busy = 66100000, eng_issue = 64000000 },
  },
  layers = {
    { design = "fomu_bnn", images = 200, values = 8400, differ = 0 },
    { design = "fomu_cnn", images = 200, values = 274400, differ = 0 },
    { design = "fomu_npu", images = 200, values = 29600, differ = 0 },
  },
}
