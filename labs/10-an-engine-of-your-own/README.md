# Lab 10: An engine of your own

Read first: the manual's chapters "Platform and engines" and "Patterns", the appendix "The
interface", and one engine of the design from its first line to its last. The shortest is
`rtl/npu/argmax_unit.sv`.

This lab takes a new instruction through every step that the instructions of the design went
through: an entry in the interface definition, an engine at the engine port, a place in the
platform, a program, a bitstream. The instruction is the addition of two buffers. A network with
a skip connection needs it to add the output of a layer to the output of an earlier one.

## The instruction

`ADD` has the opcode `0x05` and three operands.

| Operand | Meaning |
|---|---|
| `relu` | one bit: apply ReLU after saturation |
| `dst` | the buffer that receives the sums: 1 for buffer A, 2 for buffer B |
| `length` | the number of values, 1 to 2048 |

For `i` from 0 to `length - 1` it computes

```
dst[i] = saturate to -128..127 (A[i] + B[i]),   then max(., 0) if relu is set
```

The other buffer keeps its values, and so do the values of the destination from index `length`
on. `ADD` reports no result. It refuses a `length` of 0 or above 2048 and a `dst` other than 1 or
2, as rule 5 of the engine port prescribes. Nothing is written, and `done` comes with `error`
in the clock after `start`.

An instruction with `length` values takes `2 * length + 8` clocks at most, from the clock of
`start` to the clock of `done`, both included.

## What the platform offers

The engine port gives an engine one read address for the activation buffers, `a_addr`. Buffer
A or B, as `a_id` selects, answers at `a_rdata` one clock later, and buffer B answers at
`a2_rdata` from the same address, whatever `a_id` is. One value can be written per clock, to the
buffer `d_id` at `d_addr`.

Each buffer is a memory with one address per clock. In a clock in which a buffer is written,
that address is the write address, and a read of the same buffer in that clock returns nothing
of use. The testbench returns X for it.

## What is provided

| File | Contents |
|---|---|
| `add_spec.lua` | the entry of `ADD` for the interface definition, to complete |
| `add_unit.sv` | the ports of the engine. You write its body |
| `tb_add.sv` | the testbench at the engine port, with the port's assertions |
| `lab.lua` | the check |

## Part 1: the definition and the engine

1. Complete `add_spec.lua`. Choose the bytes of the three fields, and write the two texts from
   which the reference is generated. Look at where the other instructions of `spec/orrery.lua`
   keep fields of the same names, and decide whether to follow them.
2. Write `add_unit.sv`. The check generates the package `orrery_pkg` from the definition with
   your entry, so the struct `op_add_t` has the fields you defined, and the test instructions
   are written by the assembler from the same entry. The engine and the assembler therefore
   agree about the bytes without either of them stating a position.
3. Run the check until it passes.

```
luajit tools/lab.lua 10
```

It needs the simulator that comes with Radiant. The generated package is
`build/lab_10/orrery_pkg.sv`, and the test instructions are in `build/lab_10/cases.txt`.

## Part 2: the platform

The check does not cover this part. Its test is the regression of the design and the board.
Work on a branch of your own.

1. Move your entry into `spec/orrery.lua` and run `luajit tools/gen_spec.lua`. Read what changed
   in `rtl/pkg/orrery_pkg.sv` and in `docs/spec/reference.md`.
2. Give the engine a slot. `rtl/npu/eng_pkg.sv` numbers the slots and counts them, and
   `rtl/npu/npu_core.sv` fills them. Add a parameter `HAS_ADD` to the core beside the others,
   and a bit in the register `CAPS` if you want the PC to see whether a bitstream has the
   engine. The parameter has to reach the core from the top: `rtl/npu/npu_top.sv` passes the
   parameters on, and the two wrapper modules `npu_cnn_top.sv` and `npu_bnn_top.sv` set them for
   their designs.
3. Name the engine where the tools and testbenches list the engines: the sources of the designs
   in `tools/orrery.lua`, the sources of the engine benches in `tools/regress.lua`, the bind
   statements of `tb/common/eng_checks.sv`, and the parameters of `tb/common/core_bench.sv`. A
   bind statement for a module that a simulation does not compile stops that simulation, so the
   engine benches fail until the second list names the engine.
4. Write a test at the level of the core, in the manner of `tb/core/tb_seq.sv`: a program that
   fills both buffers through the link, runs `ADD` and `ARGMAX`, and reads the result and one
   buffer back. Add it to `tools/regress.lua`.
5. Run the whole regression. Every testbench that passed before must pass.
6. Build the design `npu` with the engine and compare cells and Fmax with the manual's tables.
   One build says little about Fmax. The manual's chapter "Placement as a random experiment"
   says how much.
7. Write a program for the board that uses `ADD`, with `host/cli.lua` as the model, and check
   its result against a computation on the PC.

## Questions for the report

1. Explain why no schedule reaches one clock per value with these memories, and state what
   would have to change in the platform for it. Name the engine of the design that meets the
   same limit and how it deals with it.
2. List the fields of the engine port that your engine drives. For each, name another engine
   that drives it, and say what the platform does with a field that two engines drive.
3. The engine refuses a `length` above 2048 by itself. Give the rule from the manual's appendix
   "The interface" that decides which conditions an engine checks and which the assembler
   checks, and say on which side a condition `length` at most `limit - offset` would fall if the
   instruction had an offset.
4. Give cells, flip-flops and Fmax of `npu` before and after your change, each Fmax as the mean
   of several seeds, and say whether the difference of the means is larger than the variation
   between seeds.
5. A sum of two values of eight bits needs nine bits. Derive the scale of the sum from the
   scales of the two buffers, and state the condition under which adding the stored integers is
   meaningful at all. Say what an instruction would need in addition if the scales differ by a
   factor of two.
6. Find the slowest path of your build of `npu` in its timing report. If it runs through your
   engine, describe where it begins and ends and the cells and wires on it, as the manual's
   chapter "Timing" describes a path. Say what one register on that path would cost in
   flip-flops and in clocks per instruction, and what it would gain, and give the evidence from
   a sweep of seeds.
