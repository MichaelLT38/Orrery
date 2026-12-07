# Lab 10, notes for the instructor

`add_spec.lua` and `add_unit.sv` in this folder are a solution of the first part. The second part
was carried out on 2026-12-01 on a copy of the repository at commit `eb43a69`.

## The files that the second part touched

| File | Change |
|---|---|
| `spec/orrery.lua` | the entry of `ADD`, and the bit `add` of `CAPS` |
| `rtl/npu/eng_pkg.sv` | `ENG_ADD`, and `N_ENG` from 4 to 5 |
| `rtl/npu/npu_core.sv` | the parameter `HAS_ADD`, the engine in its slot, the `CAPS` bit |
| `rtl/npu/npu_top.sv` | the parameter `HAS_ADD`, passed to the core (1 in `npu`) |
| `rtl/npu/npu_cnn_top.sv`, `npu_bnn_top.sv` | `HAS_ADD(1'b0)` |
| `rtl/npu/add_unit.sv` | the engine |
| `tools/orrery.lua` | the engine in the sources of the designs |
| `tools/regress.lua` | the engine in the sources of the engine benches, and the new test `tb_add` |
| `tb/common/eng_checks.sv` | a bind statement for the engine |
| `tb/common/core_bench.sv` | the parameter `HAS_ADD` |
| `tb/core/tb_add.sv` | the test at the level of the core |
| `host/cli.lua` | `add` in the list of what a bitstream contains |

Students who forget `tools/regress.lua` see every engine bench fail with "Failed to find
'add_unit' in hierarchical name" (vopt-2734), because the bind statement names a module that
those simulations do not compile. That happened in the first run of this trial.

The regression passed 27 of 27 with the engine in `npu`.

## Timing: a register in the engine

The first form of the engine wrote `saturate(A[i] + B[i])` in the clock in which the two values
arrived, so a path ran from the read data of one block RAM through the adder and the saturation
to the write data of another. In the build of `npu` with that engine it was the slowest path
of the whole design, with 8 logic levels. The second form, in this folder, stores the sum in a
register of eight bits and writes it one clock later, at a cost of one clock per instruction.

| `npu` | LUT4 | Fmax, seed 1 | Mean over 8 seeds | std |
|---|---:|---:|---:|---:|
| without the engine (`build/seeds_p7`) | 3,990 | 34.44 MHz | 33.81 MHz | 0.87 |
| with the engine, sum not registered | 4,122 | 29.73 MHz | 31.02 MHz | 1.34 |
| with the engine, sum registered | 4,132 | 32.13 MHz | 32.24 MHz | 0.77 |

The register raised the mean by 1.23 MHz (Welch's t = +2.25). The design with the registered
engine is still slower than the design without it, by 1.56 MHz (t = -3.82), and its slowest
path at seed 1 is no longer in the engine. It runs from the read pointer of the reply queue
to the framer, through 15 logic levels. The engine added 142 LUT4s, and the design went from 76 % to 78 %
of the chip. Question 6 of the handout asks for this analysis. Expect students to find the
first form's path, and some to argue from one seed. The point of the question is the second
sweep.

## The change itself

`platform.diff` in this folder is the second part as it was tested, against `eb43a69`, without
the generated files. To look at it in a copy of the repository:

```
git apply instructor/10-an-engine-of-your-own/platform.diff
luajit tools/gen_spec.lua
luajit tools/regress.lua
```

The board step (a program with `ADD`) was not part of this trial.
