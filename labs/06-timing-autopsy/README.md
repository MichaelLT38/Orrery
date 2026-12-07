# Lab 6: The autopsy of a slow path

Read first: the manual's chapters "From source to bitstream" and "Timing", in particular how a
path of the timing report is read and what its delay consists of, and the section on the
requantizer in "Processing elements and the requantizer".

`rq.sv` is a requantizer that does all of its work between two clock edges. It computes the
right values. On the chip it reaches less than half of the clock rate that is asked of it in
this lab. You find out where its time goes, from the timing report, and you rebuild it so that
it meets the clock.

## What is provided

| File | Contents |
|---|---|
| `rq.sv` | the requantizer in one stage, to rebuild |
| `tb_rq.sv` | its testbench: corner cases and about 8,000 random sums |
| `lab6_top.sv` | the requantizer on the chip between registers. Not to be changed |
| `lab6.pdc` | the clock that the design has to meet, 40 MHz |
| `lab.lua` | the check |

The function of the module is in the comment at the top of `rq.sv`. Its inputs are valid only in
the clock in which `in_v` is high, and a new sum can be requested in every clock. `out_v`,
`out_lane` and `y` follow a fixed number of clocks later. You choose that number, from 1 to 6.
The testbench measures it on the first sum and requires it of all others.

`lab6_top.sv` feeds the module from flip-flops and collects its outputs in flip-flops, so every
path through the module begins and ends at a register. The clock of 40 MHz is a target for this
lab. It is not the clock of the board's designs.

## Task

1. Run the check on the module as it is. The simulation passes, the build takes about two
   minutes, and the check reports Fmax and the slowest path.
2. Open the timing report that the check names. Find the slowest path and write down, in order,
   the cells it passes and the delay of each wire. Assign every step of the path to one of the
   operations of the module: selecting the lane, adding, taking 16 bits, shifting, saturating,
   ReLU. This is the autopsy. Do it before you change anything.
3. Rebuild the module as a pipeline. Decide from the autopsy where the registers go. Keep the
   function and the rule that a sum can arrive in every clock.
4. Run the check until it passes. It runs the testbench first, and then requires Fmax of at
   least 40 MHz.

## Check

```
luajit tools/lab.lua 6
```

It needs Radiant and its simulator. The reports of the build are in `build/lab_06_build/impl_1/`,
and the check names the timing report.

## Questions for the report

1. Give your autopsy of the module as handed out as a table: operation, lookup tables on the
   path, carry steps, delay of the cells, delay of the wires. State which share of the path's
   delay is in wires, and compare it with the share that the manual's chapter "Timing" reports
   for the slowest path of the design `npu`.
2. State the latency of your pipeline, its Fmax, and the number of flip-flops it added, from the
   map report. Name the stage that limits it now and what you would cut next.
3. The module as handed out reads `shift`, `relu` and `wrap16` in the clock of `in_v`. In the
   design they are constant during a layer. Say what the requantizer of the design does with
   that knowledge (`rtl/npu/requant_unit.sv`) and what it saves.
4. A requantizer with a latency of four clocks in place of one changes the schedule of every
   engine that uses it. Using the manual's count of the clocks of a fully connected layer, state
   which term of that count contains the latency, and what three more clocks of latency cost per
   image of the perceptron.
5. The build with the module as handed out ends before a bitstream is written. Find the line of
   the log that says why, and explain why a tool is right to stop there.
