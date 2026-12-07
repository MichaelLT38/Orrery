# Lab 8: The order of a sum

Read first: the manual's chapters "Wires" and "Networks of lookup tables".

The score of a class in the table network is a count of ones among 50 neurons, built as a tree
of adders. The tree joins neighbours first: neurons 0 and 1, neurons 2 and 3, then the two
pairs, and so on. A sum does not depend on the order of its terms, so the order in which the
neurons of a class enter the tree is free. The chapter "Wires" shows that this order decided whether the
design could be routed. The published design sorts the neurons along one axis. In this lab you
find a better order, using both axes of the image.

## What is provided

| File | Contents |
|---|---|
| `network.lua` | the wiring of the published network: where every first-layer neuron looks in the image, and which four of them every second-layer neuron reads |
| `cost.lua` | a model of the wiring cost of an order, and the two orders of that chapter |
| `order.lua` | the function to write |
| `write_orders.lua` | writes your orders as a file for the exporter of the network |
| `lab.lua` | the check |

Read the comment at the top of `cost.lua`. The cost of an adder is the distance in the image
between the centres of the neurons under its two inputs, and the cost of an order is the sum
over all adders of all ten trees. In this model the order "as created" costs 3,945.8 and the
published order "by anchor" costs 1,937.5.

## Task

Write the function in `order.lua`. It receives the network, the number of a class and the list
of that class's 50 neurons in the order of creation, and returns the same neurons in the order
in which they should enter the adder tree.

Your order passes if its cost is at most **1,800**, which is 7 % below the published order.

A hint. The tree has 64 leaves, of which a class fills the first 50. Its left half holds leaves
0 to 31 and its right half leaves 32 to 49, and each half is divided again in the same way. An
order is good if the neurons under every adder cover a compact part of the image.

## Check

```
luajit tools/lab.lua 8
```

The check verifies that each of your ten lists contains the neurons of its class once each, and
computes the cost.

## With Torch and Radiant: from the model to the chip

This part is not checked. The cost is a model. Whether your order is better on the chip is a
question for the place-and-route tool. Export the network with your order, map it, and place and
route it with eight seeds:

```
cd labs/08-popcount-order
luajit write_orders.lua > ../../build/lutx/mine_orders.lua
cd ../..
mkdir build\lutx\mine
copy model\lutnet_local\model.t7 build\lutx\mine
luajit tools/torch.lua sw/lua/train_lutnet.lua 0 build/lutx/mine local export order=file:build/lutx/mine_orders.lua
luajit tools/lutnet_input.lua build/lutx/mine
luajit tools/build.lua lutnet --model build/lutx/mine --as lutx_mine --map-only
luajit tools/seeds.lua --out build/seeds_lutx --designs lutx_mine
luajit tools/lutnet_report.lua mine
```

The exporter prints the accuracy of the network, which must be the 94.29 % of the published
network, because you have changed no function. The last command prints the seeds that routed and
their clock frequencies. Compare them with the published order in the table of variants in the
chapter "Wires", with the statistics of the chapter "Placement as a random experiment".

## Questions for the report

1. Give the cost of your order and describe your method in three sentences.
2. The published order sorts by the anchor, which follows the image row by row. Name the pairs
   of neighbours in that order that are far apart in the image, and say how your order treats
   them.
3. If you ran the second part, say whether the lower cost gave a higher mean clock frequency.
   State the means, the standard deviations and Welch's statistic, and what you conclude about
   the cost model.
