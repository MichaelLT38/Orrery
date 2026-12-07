# Lab 9, notes for the instructor

The six faults of `labs/09-bug-hunt/top2_unit.sv`. `top2_unit.sv` in this folder is the module
without them. The third column is the first run that fails when the fault is the only one in
the module, and the number of the 320 runs that fail then.

| Fault | Statement | Alone, shown by | Shortest input |
|---|---|---|---|
| `done` one clock early | `finish` lacks `&& !v`, so the last value is never compared | run 1: margin 133 for the values 5, 3 (315 runs) | any two values |
| a field that is not declared | `drives.a_id` is missing | the assertion `a_declared_fields`, in every clock in which the engine reads. Every run passes | any run |
| the runner-up is lost | the branch for a new largest value lacks `second <= best` | run 2: margin 133 for the values 3, 5 (84 runs) | 3, 5 |
| the tie rule | `x >= best` in place of `x > best` | run 7, "two equal maxima": index 2, expected 1 (110 runs) | 7, 7 |
| the state of the previous run | `first <= 1'b1` is missing where the run ends | run 2: index 0 and margin 0, the values of run 1 (296 runs) | two runs, the second with a smaller largest value |
| an operand that is not refused | `op.length == 0` in place of `op.length < 2` | run 316, "length 1" (1 run) | length 1 |

With all six in the module, 316 of the 320 runs fail, and the order in which students meet the
faults depends on what they correct first. The assertion fires from the first run on and fills
the log, which is a reason to correct it early.

For question 2 of the handout, the platform masks an idle engine only on the fields that it has
declared, so the stale `a_id` of this engine would be ORed into the buffer selection of the
fully connected engine. A unit test of either engine passes. The fault would show at the level
of the core as wrong sums in a layer that follows a TOP2 on buffer B (id 2 ORed into id 1 gives
3, the staging buffer).

For question 3, the fault is the missing `first <= 1'b1` where a run ends. The reset sets
`first`, so the first run after reset is correct, and every later run compares its first value
with the largest value of the run before. Each of the other five faults shows on a single start
(table above). The rule for testbenches is to start every engine at least twice in one
simulation, with different operands and without a reset in between.
