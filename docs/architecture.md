# Orrery as built

This file is a map of the repository for someone who is about to change it. The manual
(`manual/`, built to `build/manual/orrery.pdf`) explains how the designs work and why. The
interface between the PC and the chip is defined in [`spec/orrery.lua`](../spec/orrery.lua),
explained in [spec/v2-contract.md](spec/v2-contract.md) and listed in
[spec/reference.md](spec/reference.md). How the designs came to be as they are is in
[journal.md](journal.md).

## The four designs

| Design | Top module | Network | Contains |
|---|---|---|---|
| `npu` | `npu_top` | perceptron 784-64-10, 8-bit weights | MATVEC engine, eight MAC16 blocks as pairs of 8 x 8 multipliers with 24-bit accumulators in logic cells, input staging, boot loader |
| `npu_cnn` | `npu_cnn_top` | 3 x 3 convolution with 8 channels, pooling, one dense layer | CONV and MATVEC engines on eight MAC16 blocks with their own 32-bit accumulators |
| `npu_bnn` | `npu_bnn_top` | binary perceptron 784-256-10 | BNN engine (XNOR and popcount in logic cells), bit buffers |
| `lutnet` | `lutnet_top` | two layers of 4-input truth tables | the link, the registers and the network as logic |

Cells, clock frequency, speed and energy of each are in
[measurements/results.md](measurements/results.md), which a tool generates.

Each design is also built for a Fomu PVT (`fomu_npu`, `fomu_bnn`, `fomu_cnn`, `fomu_lutnet`). A
Fomu carries the same chip in a 30-ball package, with its USB connector wired to the FPGA, so its
designs contain a USB serial port. They have no boot loader, and the LUT network is a smaller one
(`model/lutnet_fomu`). [measurements/fomu.md](measurements/fomu.md) has their measurements.

## Where things are

```
spec/orrery.lua            the contract: link, address map, registers, instructions, flash image
rtl/pkg/orrery_pkg.sv      generated from it (tools/gen_spec.lua)
rtl/link/                  spi_phy and stream_phy (the two physical layers), link_framer,
                           fifo_sync, link_core; regs_unit; led_activity
rtl/mem/                   ram_dp (every block RAM), ram_sp, wmem (the four SPRAMs), mem_sys
rtl/npu/eng_pkg.sv         the engine port and its six rules
rtl/npu/                   seq_unit, boot_unit, mac_acc, mac_pair, requant_unit,
                           matvec_unit, conv_unit, xnor_unit, argmax_unit, npu_core, the tops
rtl/lutnet/                lutnet_core, lutnet_top
rtl/fomu/                  the Fomu tops, fomu_usb (clocks, resets, USB), fomu_board (light, reboot),
                           and usb_cdc/, the USB serial port core (MIT licence, from outside the project)
model/<name>/              exported models: weights, parameters, program, manifest, golden files
model/lutnet_local/        the table network as generated SystemVerilog
model/lutnet_fomu/         the smaller table network of the Fomu
constraints/               pins and the clock constraint, one file per kind of top module
scripts/build.tcl          the Radiant steps of one build
tb/                        testbenches: pe, mem, link, eng (one engine), core (through the link),
                           post (at the pins; also run on the routed netlists), common (benches, checks),
                           fomu (a Fomu design through USB, with the USB host model of usb_cdc)
host/orrery/               the PC's library: ftdi, link, flash, npu, refmodel (reference models);
                           board (which board), fomu (the Fomu as a link device), dfu (Foboot),
                           usbwin (USB and serial ports through Windows itself)
host/cli.lua               the command line for the board
app/                       the window (LÖVE)
sw/lua/                    training and export scripts (Torch)
tools/                     build, regression, reports, measurements, manual generators
manual/                    the textbook and the quick start (LuaLaTeX)
labs/                      the labs
bitstreams/                the published bitstreams and their fingerprints
docs/measurements/         generated reports and recorded measurements
```

## Structure of a design with a program

`npu_core` is the platform with the engines of one bitstream.

- `link_core`: PHY, reply queue, framer. Its outputs are a byte-wide memory port and the start
  and done of a program. The parameter `STREAM` chooses the PHY: `spi_phy` for the UPduino,
  `stream_phy` for a byte stream such as the Fomu's USB serial port.
- `mem_sys`: every memory, each with a host port and an engine port. `regs_unit` holds the
  registers.
- `seq_unit`: fetches instructions and starts the engine in slot `opcode - 1`.
- `boot_unit` (only in `npu`): loads a model from flash through the host port and tests it.
- Eight processing elements (`mac_acc` or `mac_pair`) and one `requant_unit`.
- The engines. Each has the port of `eng_pkg`: one request struct in, one response struct out,
  and a constant that says which response fields it drives. The platform ORs the responses.

Parameters of `npu_core` select the contents: `HAS_MATVEC`, `HAS_CONV`, `HAS_BNN`, `HAS_DUAL`,
`HAS_STAGE`, `HAS_BOOT`, `ACC_W`.

## Rules that the sources rely on

1. Every memory read returns its data one clock after the address.
2. A block RAM is never read and written in the same row in one clock, and its read data are
   used only in the clock after a read (`rtl/mem/ram_dp.sv`). No memory is inferred. A build in
   which Synplify infers one is refused (`tools/build.lua`).
3. A processing element is given no operand in the clock before a new sum starts
   (`rtl/npu/eng_pkg.sv`, rule 6).
4. An engine refuses every operand that is out of range by itself. Conditions on products of
   operands are checked by the assembler (`spec/orrery.lua`, `limits`).
5. No number of the contract is written in a second place. Change `spec/orrery.lua` and run
   `luajit tools/gen_spec.lua`.
6. A published bitstream is recorded with a fingerprint of its sources
   (`bitstreams/BUILD_INFO.txt`, `tools/check_bitstreams.lua`).

## To add an engine

1. Define its instruction in `spec/orrery.lua` and regenerate the package.
2. Write the engine with the port of `eng_pkg`, and set its `drives` constant.
3. Give it a slot in `eng_pkg` (`eng_e`, `N_ENG`) and instantiate it in `npu_core` beside the
   others.
4. Add a testbench at the engine port (`tb/eng/`) and bind the port checker to it
   (`tb/common/eng_checks.sv`).

The capstone lab does this for one engine.

## Commands

[toolflow.md](toolflow.md) lists them. The three that verify a change are

```
luajit tools/regress.lua          27 simulation runs
luajit tools/sim_post.lua npu     one routed design with its delays
luajit host/cli.lua board-test    all four designs on the board, 10,000 images each
```
