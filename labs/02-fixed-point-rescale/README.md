# Lab 2: Rescaling with a fixed-point multiplier

Read first: the section "Rescaling to eight bits" of the manual's chapter "Integer arithmetic
for inference", and the section "The requantizer" of the chapter "Processing elements and the
requantizer".

The designs of the manual restrict the scale of a layer's output so that rescaling is a shift.
The first of the two sections shows that this costs up to one bit of resolution. The general method multiplies the
sum by a constant first. The eight multipliers of the chip are occupied, so the multiplication
has to be made from logic cells, and it may take several clocks, because a requantizer is used
once per output and not once per product.

In this lab you build that multiplier and the rounding, clamp and ReLU behind it.

## The function

Write the factor `M` of the rescaling as

```
M = (m0 / 65536) * 2^(-shift)        32768 <= m0 <= 65535,   0 <= shift <= 15
```

so that `m0 / 65536` lies between one half and one. For a sum `acc` the module computes

```
p = acc * m0                                      exact, 48 bits
q = floor((p + 2^(15 + shift)) / 2^(16 + shift))  rounds to nearest, halves up
y = min(max(q, -128), 127), and max(y, 0) if relu is set
```

## What is provided

| File | Contents |
|---|---|
| `rescale_fp.sv` | the module's ports. You write its body |
| `tb_rescale_fp.sv` | the testbench: corner cases and 3,000 random cases against the function above |
| `answers.lua` | two numbers to fill in |
| `lab.lua` | the check |

## Task

1. Write the module `rescale_fp`. Its inputs are valid in the clock in which `in_v` is high.
   It answers with `out_v` high for one clock, together with `y`, at most 24 clocks later. A new
   input comes only after the answer.
2. The module must not contain a multiplication operator. Build the product from additions and
   shifts over several clocks.
3. Fill in `answers.lua`: the values of `m0` and `shift` that represent the factor
   `M = 1 / 2880` with the smallest error.

## Check

```
luajit tools/lab.lua 2
```

It needs the simulator that comes with Radiant. The check refuses a module that contains `*`,
runs the testbench, and compares the two answers.

## Questions for the report

1. Estimate the logic cells of your module with the rules of the section "The logic cell" in the
   chapter "The chip and the board": one cell per bit of an adder, and one per flip-flop that
   follows no logic. Compare with the requantizer of the design `npu_cnn` in the tables of cells
   by module in the chapter "From source to bitstream".
2. A layer hands eight sums to the requantizer in eight consecutive clocks. Describe two ways to
   use your module in that position, one that costs clocks and one that costs cells, and give
   the clocks per group of the fully connected engine for the first.
3. With the paragraph "The cost of the restriction" of the section on rescaling, give the loss
   in decibels that this module removes for a layer whose largest sum is `A = 181`.
