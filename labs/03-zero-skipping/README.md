# Lab 3: Skipping the zeros

Read first: the manual's chapters "Integer arithmetic for inference" and "The fully connected
engine", in particular its count of the clocks of a layer.

The fully connected engine gives every input of a layer to the multipliers, one per clock. An
input that is zero adds nothing to any sum, and its clock is spent for nothing. The image of a
digit is mostly background, and a ReLU sets every negative value to zero. In this lab you
measure how many inputs are zero, compute what an engine that skips them would gain, and build
the circuit that such an engine needs first, which turns a row of flags into the positions of
the inputs that are not zero.

## The engine with zero skipping

Each buffer gets a second memory of one bit per value, the flag "this value is not zero",
stored in rows of 64 flags. For every group of eight outputs the engine reads the flags of the
layer's inputs row by row. Reading one row takes one clock, in which no product is formed. For
every flag that is set, the engine then reads the input and its weight row and forms the eight
products, one input per clock, as today. A group therefore takes

```
ceil(n_in / 64)  +  (number of inputs that are not zero)  +  19     clocks
```

in place of `n_in + 19`, and a layer takes the sum over its groups plus 4, as today. The ARGMAX
that ends the program is unchanged at 12 clocks for ten values. Without skipping, the program of
the perceptron takes 6,610 clocks.

## What is provided

| File | Contents |
|---|---|
| `activations.lua` | the inputs of both layers of the perceptron for 100 test images |
| `clocks.lua` | the clock count of the engine as it is today, to change |
| `layers.lua`, `expected.lua` | test layers for the check, and the expected counts |
| `nz_scan.sv` | the ports of the scanner. You write its body |
| `tb_nz_scan.sv` | its testbench: about 2,000 rows of every density |
| `answers.lua` | five numbers to fill in |
| `lab.lua` | the check |

## Task

1. Change `clocks.lua` so that both functions count the clocks of the engine with zero skipping.
2. Write a short script of your own that reads `activations.lua` and prints what `answers.lua`
   asks for. Fill in `answers.lua`.
3. Write the module `nz_scan`.

   | Port | Meaning |
   |---|---|
   | `load`, `row` | In a clock in which `load` is high, the module takes `row`. Bit `i` of the row is the flag of input `i` |
   | `valid`, `index` | In the clock after `load`, and in every following clock until the row is done, `valid` is high and `index` is the position of a flag that is set. The positions come in rising order, one per clock, without a clock in between |
   | `last` | High together with `valid` in the clock of the last position of the row |

   A row without a set flag gives no clock with `valid`. A new row is offered only in a clock in
   which `valid` is low or `last` is high. When it is offered in the clock of `last`, its first
   position follows in the next clock, so that an engine loses no clock between two rows.

## Check

```
luajit tools/lab.lua 3
```

It needs the simulator that comes with Radiant. The check tests `clocks.lua` on twelve test
layers and on the 100 images, runs the testbench of the scanner, and compares the five answers.

## Questions for the report

1. Your scanner finds the lowest set flag among 64 between two clock edges. Estimate the number
   of lookup tables with four inputs between a flip-flop of the row and a flip-flop behind
   `index`, and compare it with the slowest path of the design `npu` in the manual's chapter
   "Timing". Propose a form of the scanner that needs fewer levels and say what it costs in
   clocks per row.
2. The flags of the second layer's inputs can be written by the first layer as it stores its
   outputs. Say which signal of the requantizer's output decides a flag. For the image there is
   no previous layer. Give two ways to obtain its flags, one on the PC and one on the chip, and
   the cost of each in bytes on the link or in clocks.
3. The speed-up you measured is smaller than the share of zeros suggests. Name the two terms of
   the clock count that do not shrink, and give the speed-up that an image without any ink
   would reach.
4. The engine with zero skipping takes a number of clocks that depends on the image. State one
   consequence for the PC's software, which today knows how long a program takes, and one for
   the mode with two images per pass, in which both images share the same clocks.
