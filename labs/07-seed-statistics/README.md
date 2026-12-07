# Lab 7: Reading a seed sweep

Read first: the manual's chapter "Placement as a random experiment".

One build of a design reports one clock frequency. This lab works with the sweeps of this
project, eight builds of each design that differ only in the placement seed, and asks what can
and cannot be concluded from them.

## What is provided

| File | Contents |
|---|---|
| `sweeps.lua` | Fmax of every seed of every design, for three states of the sources |
| `stats.lua` | four functions to write |
| `tests.lua` | the lists on which the check tries your functions |
| `answers.lua` | five numbers to fill in |
| `lab.lua` | the check |

`sweeps.lua` returns a table. `sweeps.access_check_before.npu` is the list of the eight values of
the design `npu` before the rewrite of the link's access check, and so on.

## Task

1. Write the four functions of `stats.lua`:
   - `M.mean(list)` and `M.std(list)`, the mean and the standard deviation as the section "A
     design has a distribution" defines them;
   - `M.welch(a, b)`, which returns Welch's statistic for the change from list `a` to list `b`,
     and the standard error of the difference, both from the section "Deciding whether a change
     helped";
   - `M.seeds_needed(s, delta)`, the smallest number of seeds per version that satisfies the
     condition of the section "How many seeds".
2. Use them on `sweeps.lua` to fill in `answers.lua`. Round as the file says.

## Check

```
luajit tools/lab.lua 7
```

The check compares your functions with stored results on the lists of `tests.lua`, to nine
digits, and compares your five answers.

## With Radiant: a sweep of your own

This part is not checked. Build a design and sweep it:

```
luajit tools/build.lua npu_bnn
luajit tools/seeds.lua --out build/seeds_mine --designs npu_bnn --seeds 1,2,3,4,5,6,7,8,9,10,11,12
luajit tools/report.lua --seeds build/seeds_mine npu_bnn
```

Compare the mean and the standard deviation of your twelve seeds with the eight of
`sweeps.operand_checks.npu_bnn`. The first eight of your values should be the same numbers,
because a build is repeatable.

## Questions for the report

1. The mean of `npu_bnn` fell after a change that added one comparison of two bits. Give two
   explanations, and describe an experiment that would tell them apart.
2. A colleague builds a design once before and once after a change and reports a gain of
   0.9 MHz. Using the standard deviations in `sweeps.lua`, estimate how often two builds of the
   same sources differ by that much or more.
3. The table network passes 28.8 MHz on six of eight seeds. State what you would write in a
   data sheet about its highest clock frequency, and what you would do before writing it.
