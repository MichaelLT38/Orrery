# Lab 1: The accumulator bound of a layer

Read first: the section "The width of the accumulator" of the manual's chapter "Integer
arithmetic for inference", and the section "Accumulator width" of the chapter "Convolution in
integers".

An accumulator that is too narrow gives wrong answers, and one that is too wide costs a logic
cell per bit in the design with accumulators in logic cells. In this lab you write the function
that the exporter uses to prove how wide the accumulators of a model must be, and you apply it.

## What is provided

| File | Contents |
|---|---|
| `bound.lua` | the two functions to write, with their interfaces |
| `models.lua` | the layers of the exported models of this repository as Lua objects |
| `answers.lua` | three numbers to fill in |
| `lab.lua` | the check |

A layer is a table with the fields

```
layer.n_in, layer.n_out      numbers of inputs and outputs
layer.w(o, i)                weight of output o for input i, an integer from -127 to 127 (both from 0)
layer.start(o)               start value of the accumulator of output o
```

## Task

1. Write `M.proven(layer, X)` in `bound.lua`. The inputs of the layer have magnitudes of at most
   `X`. Return the bound `B` of the proposition on the width of the accumulator for the layer, which is the largest bound of its
   outputs, and the width in bits of a two's-complement register that holds every partial sum.

2. Write `M.final_range(layer, X)`. The inputs lie between 0 and `X`. Return the smallest and the
   largest value that a final sum of the layer can take, and the width of a register that holds
   both. (An exercise of the first chapter derives this interval.)

3. Use your functions and `models.lua` to fill in `answers.lua`:
   - the width that the perceptron of this repository needs, by `M.proven` over both layers;
   - the width that the convolutional network needs;
   - the width that a layer with 4,096 inputs needs when only its shape is known, with weights
     and inputs up to 127 in magnitude and a start value of zero.

## Check

```
luajit tools/lab.lua 1
```

The check calls your two functions on twelve random layers and compares the results with stored
values, and it compares your three answers. It prints PASS, or FAIL with the first difference.

## Questions for the report

1. For the first layer of the perceptron, compare the width from `M.proven` with the width from
   `M.final_range`. Explain why the hardware cannot use the smaller one for an accumulator that
   saturates, and why it could for one that wraps around.
2. The design `npu` has accumulators of 24 bits in logic cells. How many flip-flops would
   accumulators of the width of answer 1 save in its 16 accumulators?
