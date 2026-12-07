# Lab 8, notes for the instructor

`order.lua` divides the neurons of a class as the adder tree divides its leaves: 32 and the rest,
then 16 and the rest, and so on, each time along the direction in which the set is spread
furthest. Its cost in the lab's model is 1,679.2, against 1,937.5 for the published order and
3,945.8 for the order of creation.

The second part of the lab was run with this order on 2026-11-27 (variant `kd`):

| Order | Seeds routed | Fmax mean | std | min | max |
|---|---:|---:|---:|---:|---:|
| published, by anchor (`base_s`) | 8 of 8 | 29.26 MHz | 0.77 | 28.09 | 30.05 |
| this solution (`kd`) | 8 of 8 | 28.66 MHz | 0.49 | 28.14 | 29.50 |

The difference of the means is -0.60 MHz with a standard error of 0.32, so Welch's statistic is
-1.9. The order with the lower model cost is not faster on the chip, and may be slower. That is
the expected result of the second part. The model captures what made the first design
unroutable, and it does not rank orders that are both good. Students who find a higher mean
should be asked for the statistic before the conclusion.

`make_data.lua` writes `network.lua` from the saved model and needs the Torch build.
