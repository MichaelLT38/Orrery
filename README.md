# Orrery: four neural-network accelerators on one small FPGA

Orrery is a study of how neural processing units are designed, written for teaching. It consists
of four designs for the UPduino 3.0, a board with a Lattice iCE40UP5K FPGA (5,280 logic cells,
8 multipliers, 128 KB of RAM). Each design recognises handwritten digits in a different way, and
each is checked bit for bit against a software model on all 10,000 test images of MNIST.

<!-- results:begin -->
| Design | Network | Accuracy | Logic cells of 5,280 | Clocks per image | Images per second on the chip | Energy per image (estimate) |
|---|---|---:|---:|---:|---:|---:|
| `npu` | MLP 784-64-10, INT8 | 97.58 % | 3,990 | 6,670 | 3,598 | 2.05 uJ |
| `npu_cnn` | CNN: 3x3 conv, 8 channels, pool, FC 1352-10, INT8 | 96.67 % | 3,525 | 9,615 | 2,496 | 6.36 uJ |
| `npu_bnn` | binarized MLP 784-256-10 | 95.48 % | 3,170 | 3,424 | 7,009 | 1.32 uJ |
| `lutnet` | LUT network 576-1024-500-10 | 94.29 % | 4,278 | 8 | 3,000,000 | at least 0.6 nJ |
<!-- results:end -->

The table is written by `tools/results.lua` from the build reports and from measurements on the
board. [docs/measurements/results.md](docs/measurements/results.md) has the full version.

- **`npu`** computes a perceptron with 8-bit weights on eight multipliers, eight outputs at a
  time. It loads its model from the flash chip at power-up and tests itself.
- **`npu_cnn`** adds a convolution engine that keeps its weights in place and passes the pixels
  from multiplier to multiplier.
- **`npu_bnn`** computes a network whose weights and activations are single bits, with XNOR
  gates and a counter of ones and no multiplier.
- **`lutnet`** is a network that was trained as truth tables. Each neuron is one logic cell,
  and the network is the circuit.

The four designs also run on a **Fomu PVT**, a board with the same chip inside a case that fits
into a USB socket. The Fomu designs contain a USB serial port, receive their models over USB and
return to the Fomu's boot loader when the PC asks. Their LUT network is a smaller one, because
the UPduino's does not fit beside the USB core.
[docs/measurements/fomu.md](docs/measurements/fomu.md) has their results.

## Read

| | |
|---|---|
| [docs/Orrery_QuickStart.pdf](docs/Orrery_QuickStart.pdf) | a board running in a few minutes |
| [docs/Orrery_Manual.pdf](docs/Orrery_Manual.pdf) | the textbook: the mathematics, the hardware module by module, physical design, verification, and the labs |
| [docs/architecture.md](docs/architecture.md) | a map of the repository for someone who is about to change it |
| [docs/spec/reference.md](docs/spec/reference.md) | the interface between the PC and the chip, generated from `spec/orrery.lua` |
| [docs/toolflow.md](docs/toolflow.md) | every command |
| [docs/journal.md](docs/journal.md) | how the designs were built, with the measurement behind each decision |
| [labs/README.md](labs/README.md) | ten labs, each with a check: `luajit tools/lab.lua` |
| [docs/syllabus.md](docs/syllabus.md) | the manual and the labs as a course of fourteen weeks |

## Run it

With the player, nothing is installed. Unzip `Orrery-player-2.0.zip`, plug in the board, start
`Orrery.exe`, choose "Set up a new board" the first time, and draw a digit. The player is built by
`luajit tools/release.lua`.

From the repository, with [LuaJIT](https://luajit.org) 2.1 on the path:

```
luajit tools/get_mnist.lua              the MNIST files, once
luajit host/cli.lua program npu         write a design to the board: npu, npu_cnn, npu_bnn, lutnet
luajit host/cli.lua flash-model         the model for the boot loader of npu, once
luajit host/cli.lua run                 classify the 10,000 test images
luajit host/cli.lua board-test          all four designs against the software model
love app                                the window (needs LÖVE 11.5)
```

The board needs the FTDI driver for its USB chip, which Windows installs by itself when the
board is first plugged in.

With a Fomu, add `--board fomu` while a UPduino is also plugged in. `program` then loads the
design through the Fomu's boot loader, Foboot, and the design stays until the Fomu is unplugged.
The designs are USB serial ports, for which Windows has its own driver. Foboot needs the WinUSB
driver, which the Fomu documentation installs once with Zadig.

## Change it

| To | You need | Start with |
|---|---|---|
| simulate | Lattice Radiant 2025.2.1, for its edition of Questa | `luajit tools/regress.lua` |
| build a bitstream | Radiant (Synplify Pro) | `luajit tools/build.lua npu` |
| train a model | the Torch build described in [docs/toolflow.md](docs/toolflow.md) | `luajit tools/torch.lua sw/lua/train_mlp.lua 15` |
| build the manual | MiKTeX | `luajit manual/build.lua` |

The exported models and the built bitstreams are in the repository, so none of these is needed
to run a board.

The interface between the PC and the chip is defined once, in `spec/orrery.lua`. The
SystemVerilog package, the reference and the tables of the manual are generated from it, and the
PC's software loads it.

## Labs

`labs/` contains the labs of the manual's last part. Each has a handout, starter files and a
check that prints PASS or FAIL: `luajit tools/lab.lua <number>`.

## Layout

```
spec/        the contract          rtl/         the designs          tb/      testbenches
host/        the PC's library      app/         the window           sw/lua/  training and export
model/       exported models       bitstreams/  published bitstreams tools/   build, test, measure
manual/      textbook, quick start labs/        the labs             docs/    measurements, notes
```

## License

MIT. See [LICENSE](LICENSE). The USB core of the Fomu designs, `rtl/fomu/usb_cdc`, and its
host model in `tb/fomu` come from the project usb_cdc by ulixxe, also under the MIT licence; see
`rtl/fomu/usb_cdc/README.md`.
