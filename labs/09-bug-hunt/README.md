# Lab 9: Faults in a small engine

Read first: the manual's chapters "Platform and engines" (the engine port and its rules)
and "Simulation" (the levels of testbenches, and what an assertion is for). The file
`rtl/npu/eng_pkg.sv` states the rules of the engine port, and `rtl/npu/argmax_unit.sv` is a
working engine of the same size as the one in this lab.

A colleague wrote a new engine, `top2_unit`, and left. It has never passed its testbench. The
module contains several faults. You find each one, explain it and correct it.

## The specification

TOP2 reads `length` signed 8-bit values from an activation buffer and reports two things about
them in its 16-bit result.

| Bits | Contents |
|---|---|
| 7:0 | the index of the largest value. If several values are the largest, the lowest of their indexes |
| 15:8 | the margin: the largest value minus the largest of the values at all other indexes, 0 to 255 |

If the largest value occurs twice, the margin is zero.

Its operands are those of ARGMAX: `src` is 1 for buffer A or 2 for buffer B, and `length` is 2 to
256. Any other operand is refused as rule 5 of the engine port prescribes. Nothing is read,
and `done` is reported together with `error` in the clock after `start`.

The engine issues one address per clock, beginning in the clock of `start`. A value comes back
one clock after its address. `n` values take `n + 2` clocks, counted from the clock of `start`
to the clock of `done`, both included. The engine can be started again in the clock after
`done`. It keeps the rules of the engine port, which the testbench checks with the assertions of
`tb/common/eng_checks.sv`.

## What is provided

| File | Contents |
|---|---|
| `top2_unit.sv` | the engine, with its faults |
| `tb_top2.sv` | the testbench: directed runs, 300 random runs, illegal operands |
| `answers.lua` | two numbers to fill in |
| `lab.lua` | the check |

## Task

1. Run the check. It fails, and it names the log of the simulation. The log has one line for
   each of the first twelve runs that failed, and the messages of the assertions.
2. Take the first failing run. Find out what the engine did in it, clock by clock, before you
   read the source for a cause. The testbench prints every clock of one run:

   ```
   luajit tools/lab.lua 9 --plus +SHOW=3
   ```

   prints run 3 into the log. You can add `$display` statements of your own to the module.
3. Correct the fault and run the check again. Repeat until the testbench passes. Correct one
   fault at a time, and note for each one the run that showed it, what the engine did, the cause
   and the correction.
4. Fill in `answers.lua`.

A fault, for the count in `answers.lua`, is one statement of the module that is wrong or
missing. Each fault of this module is corrected by changing one statement or by adding one.

## Check

```
luajit tools/lab.lua 9
```

It needs the simulator that comes with Radiant.

## Questions for the report

1. For each fault give the shortest input you can find that shows it, and say whether the
   result, the number of clocks or an assertion showed it.
2. One of the faults leaves every result and every clock count correct. Describe what it would
   do in a bitstream that contains this engine and the fully connected engine, using the
   paragraph on combining the engines' responses at the top of `rtl/npu/eng_pkg.sv`. State which
   testbench level of the manual's table of testbenches would find it if the assertion did not
   exist.
3. One of the faults is invisible in a testbench that starts the engine only once after reset.
   Name it, and write down the rule for testbenches that follows.
4. The engine computes the margin with an 8-bit subtraction of two signed 8-bit values, whose
   difference can be as large as 255. Explain why the eight bits of the result are still exact.
