# Lab 4: Two images in the convolution engine

Read first: the section "Mapping the convolution onto space and time" of the manual's chapter
"Schedules and dataflows", and the chapters "Processing elements and the requantizer" and "The
convolution engine".

The fully connected engine has a mode in which every multiplier block computes for two images
at once. The convolution engine has none. This lab is a design study. You work out the schedule
that such a mode would need, check it with a small program, and decide from numbers whether the
mode is worth building.

## The setting

Each processing element is a multiplier block in its mode with two 8 x 8 multipliers
(`mac_pair`). It holds two sums, one per image, and both receive a product in the same clock:
the pixel of image 1 and the pixel of image 2 under the same tap, each times the same weight.
The rules of the chapter on the processing elements apply to both sums of an element together:

1. An element is given one tap per clock at most.
2. An element starts its two new sums in the clock of the first tap of the next position. That
   start clears both accumulators.
3. No tap is given to an element in the clock before such a start.
4. A sum can be handed to the requantizer from two clocks after its last tap until the clock of
   the start, that clock included.
5. The requantizer takes one sum per clock. A position produces 16 sums, two per element.
6. The pixels pass from element to element through registers, so element `c + 1` sees every tap
   a fixed number of clocks after element `c`. That number may be zero.

## What is provided

| File | Contents |
|---|---|
| `schedule.lua` | the schedule of the present engine for one image, to change |
| `answers.lua` | seven numbers to fill in |
| `lab.lua` | the check, which tests a schedule against the six rules |

A schedule is three things: the period, which is the number of clocks from one position to the
next; the clock in which element `c` is given tap `t` of position `p`; and the clock in which the
sum of image `i` of element `c` for position `p` is handed over.

## Task

1. Change `schedule.lua` into a schedule for two images that keeps all six rules, with the
   shortest period you can find. The check accepts a period of 16 clocks or less.
2. Fill in `answers.lua`. The file says what each number is.

## Check

```
luajit tools/lab.lua 4
```

The check evaluates your schedule for the first six positions and reports the first rule that
it breaks, with the clocks involved.

## Questions for the report

1. Prove that no schedule with one requantizer has a shorter period than yours.
2. A second requantizer removes rule 5 as the limit. Using the tables of cells by module in the
   manual's chapter "From source to bitstream", estimate
   the logic cells of the design `npu_cnn` with accumulators in logic cells, a second
   requantizer and a second row buffer for the pooling, as a share of the chip. State what else
   in the platform would have to change, starting from the engine port of the chapter "Platform
   and engines".
3. Decide whether you would build the mode with one requantizer, with two, or not at all, and
   give the two numbers that decide it for you.
