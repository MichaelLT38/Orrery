# Build journal

This file records how the designs were built, in order, with the measurement behind each
decision. Version 1 was called LatticeAI and was built in milestones M0 to M9 between
2026-11-24 and 2026-11-26. Version 2, Orrery, reworked it from 2026-11-26 on. Numbers in this
file are those that were measured at the time. The present numbers are in [measurements/results.md](measurements/results.md).

## Version 1

### M1 and M2: the link and the memories

- The link is clocked SPI through the FT232H's MPSSE pins: SCK on pin 15 and MOSI on pin 14 in,
  MISO on pin 17 out and released unless a reply is sent. The flash chip's select on pin 16
  stays high. A UART was considered and dropped. The chip's oscillator is too inaccurate for
  one, and the board's 12 MHz oscillator reaches the FPGA only through a solder jumper.
- A frame starts with the word `A5 C3`, found at any bit offset.
- Measured: 508 KB/s of payload at an SPI clock of 5 MHz, and the whole 128 KB weight memory
  written in 0.24 s.
- The weight memory is read by the datapath at 64 bits per clock, 192 MB/s. The link is about
  350 times slower. Weights are therefore loaded once and kept.

### M3 and M4: one multiplier, then eight

- A dot-product engine on one MAC16 was bit-exact against the Lua model on 392,000 products.
- The MATVEC engine uses eight MAC16 blocks, one per output, with one activation sent to all
  eight per clock. The MNIST perceptron (784-64-10, trained in Lua on Torch, 97.59 % in floating
  point and 97.58 % in INT8) ran on the board with every layer bit-exact.
- The dot-product engine and the MATVEC engine together needed nine multipliers. The ninth was
  built from logic cells: 50 % of the cells and 18.5 MHz. The dot-product engine left the
  bitstream.
- The requantization in one clock (select one of eight accumulators, add the bias, shift,
  clamp) missed 24 MHz by 12 ns. It became a pipeline.

### M5 and M6: programs, and a board that starts alone

- A sequencer runs a stored program of 16-byte instructions. The exporter writes the program
  with the model.
- All 10,000 test images on the board: 97.58 %, identical to the Lua model on every image.
- The boot loader reads a model from the flash at power-up and tests it on 100 stored images.
- A bidirectional pin of this chip needs the pull mode `100K` in the constraint file. Pin 16
  has no pull-up of its own, and a resistor on the board holds the flash's select high.

### M7: the binary network

- 784 binarized pixels, 256 hidden neurons, 10 scores, with one bias per neuron: 89.33 %.
  Version 2 added batch normalisation, folded into the thresholds, and reached 95.48 % on the
  same hardware.
- One 64-bit row of weights per clock, XNOR and popcount in logic cells, no multiplier.
- The INT8 engine and the binary engine together filled 99 % of the cells and reached 21.8 MHz.
  Since then each network has its own bitstream.
- The first export put the hidden thresholds where they overlapped the output constants. The
  hidden bits were right and every score was off by about 700. 99.2 % of the answers still
  agreed with the model. The comparison of every score found it, and the exporter now refuses
  overlapping blocks.

### M8: the table network

- 1,024 and 500 neurons that are 4-input truth tables, trained through the multilinear
  extension of the table lookup. 94.28 %, and the trained network is the circuit.
- With random connections between the layers more than 200 connections could not be routed at
  81 % of the cells. With the first layer sorted by position and each second-layer neuron
  reading from a window of 48 places, the design could be built with ten placement passes.
  Version 2 found the larger cause (see below).
- An addressed input register sent every byte to 98 positions and could not be routed. A shift
  register replaced it.
- The generated search for the largest score was a chain of nine comparisons, 14.4 MHz. A
  tournament over four clocks replaced it.
- Synplify does not accept a structure literal as a function argument or a field select on a
  function's result.

### M9: the convolution

- A 3 x 3 convolution with eight channels, pooling and one dense layer: 96.67 % in INT8.
- The convolution engine keeps the nine weights of each channel beside its multiplier and passes
  the pixels from multiplier to multiplier. The same eight multipliers serve both engines.
- The first form had a requantizer of its own: 92 % of the cells and one connection unrouted.
  One requantizer behind the multipliers for both engines: 78 %, and routed.
- Nine stored tap offsets (99 flip-flops and a multiplexer) became an address walker with two
  registers.
- **Correction.** Version 1 recorded as a saving that Synplify had put each multiplier's ring of
  nine weights into a block RAM in place of 576 flip-flops. That RAM was read and written at
  one address in every clock, which the block RAM does not define. It worked on the board and
  failed in the simulation of the routed design. See "The row rule" below.

### Dual 8 x 8 and the status light

- Each MAC16 as two 8 x 8 multipliers computes one layer for two images in one pass over the
  weights. The halves of the block's own accumulator are 16 bits, so the accumulators are in
  logic cells. With 16-bit accumulators the perceptron falls to 12.6 %.
- A program takes a third of a millisecond. The light holds "working" for 0.4 s and "ready"
  for 0.3 s so that it can be seen.

## The audit, 2026-11-26

An audit of version 1 found five structural problems: no common port for the engines, every
encoding space full, the instruction set written out by hand in six places, a PC side in
PowerShell, C# and JavaScript, and a manual with weak structure and factual errors that gave
physical design one short chapter. The owner approved a rework in phases, with two rules: flaws
are fixed in the main design and not left as exercises, and all text is written in plain prose.

## Version 2

### Phases 0 to 3: baseline, contract, host, structure

- The clock constraint was 41.667 ns, the nominal period. The oscillator may be 10 % fast, so
  the constraint became 37.879 ns. In two of the four builds the old constraint had matched no
  net and had been dropped with a warning.
- One Lua file defines the contract and generates the SystemVerilog package and the reference.
- The PC side was rewritten in Lua on LuaJIT and proven on the version 1 hardware before any
  hardware changed.
- The platform and the engines were separated by one port of two packed structs, with no change
  of behaviour. Area fell in all four designs, and eight-seed sweeps showed no significant
  change of Fmax.

### Phase 4: version 2 behaviour

- The bias and the rounding constant are loaded into the accumulator as its start value. The
  34-bit adder of the requantizer and one pipeline stage went.
- The exporter proves the width that a model's sums need (22 bits for the perceptron), the chip
  reports its width, and the PC and the boot loader refuse a model that does not fit.
- The link has a checksum on every frame and reply, a flat address map, and registers in place
  of special commands.

### The row rule

- The first simulation of a routed design failed. A block RAM is 256 rows of 16 bits. In its
  narrower shapes several addresses share a row, and the chip defines no read data for a row
  that is written in the same clock. Lattice's model returns X. The chip on this board returns
  the old data, so every board test had passed.
- Four places broke the rule: two chains of registers that Synplify had turned into RAMs, the
  reply queue, the staging banks, and every single-port memory in the clock of a write.
- Every block RAM is now an instance of the primitive through `ram_dp`, with the rule checked in
  simulation. A build in which Synplify infers a RAM is refused.
- Synplify had reported the case with warning FX107 in every build of version 1.
- An inferred RAM with a read enable cost a holding register and a multiplexer per bit: 393
  cells in `npu_cnn`.

### Phase 5: measurements

- A violated timing check at the first clock edge of a post-route simulation set a flip-flop
  to X for good. The simulations run with the notifier off, and a tool sorts every violation.
- The framer's access check (a size lookup and an 18-bit comparison, 22 levels) was the slowest
  path of two designs. Region sizes are powers of two, so the check became an OR of address
  bits. Mean Fmax over eight seeds rose by 2.5 MHz in `npu` and by 2.8 MHz in `npu_cnn`.
- The table network's congestion came from the order in which the neurons of a class enter its
  adder tree. Numbered by the position of their inputs, the same network routes on 8 of 8
  seeds; numbered as created, on 2 of 8. A smaller window between the layers costs accuracy and
  does not help by itself.
- A change inside one module changed the cell counts of untouched modules by tens of cells.
  A difference of a hundred cells between two builds is not evidence about a change.
- Power is estimated with Radiant's calculator from an activity factor that is measured in the
  post-route simulation.

### Phase 6: front end and tools

- The window is a LÖVE program on the Lua host library. The player is that program appended to
  the LÖVE runtime, with bitstreams, models and 1,000 test images, and needs no installation.
- Every script is Lua or Tcl. PowerShell, the browser dashboard and the version 1 leftovers were
  removed after parity was shown.
- A rebuild after comment-only changes gave the same configuration data in all four
  bitstreams.

### Phase 7: the manual, and what writing it found

- Every simulation of the link had run at an SPI clock of 3 MHz, and the PC uses 5 MHz. The
  link's testbench now takes both clocks from the command line. The link needs more than three
  chip clocks per bit: 5 and 6 MHz pass with the oscillator at either end of its tolerance,
  7.5 MHz fails with a slow oscillator.
- The contract promised that engines refuse sizes outside their range, and a few oversize
  operands wrapped inside a memory. Engines now refuse every single operand that is out of
  range. Conditions on products of operands are checked by the assembler.
- Those checks moved the mean Fmax by -1.0 to -2.4 MHz, also in the design where the change was
  one comparison of two bits. A source change resamples the choices of synthesis, and a seed
  sweep does not measure that part of the variation.
- The results table had given the SPI clock as 3 MHz. The board test now records the rate it
  used, and the chip's utilisation counters.

### Phase 8: the labs, and what building them found

- Ten labs, each with a check that the solution passes and the lab as handed out fails. Writing
  the checks found two faults in testbenches. The link's test of the RUN queue assumed an SPI
  clock of at least 2 MHz, and the testbench of the rescaling lab had a literal that overflowed
  32 bits in its corner cases.
- The solution of lab 5, a physical layer with SCK as its clock, passes the link's testbench from
  0.5 to 15 MHz. The design keeps the sampled layer, whose limit lies between 6 and 7.5 MHz.
- The second part of lab 10 added an engine to `npu` on a copy of the repository. Its first
  form put an adder and a saturation between two block RAMs, which became the slowest path of
  the design. A register on that path recovered 1.2 MHz of mean Fmax. The design with the engine
  is still 1.6 MHz slower than without it, with the slowest path elsewhere, which is the
  resampling of synthesis that Phase 7 measured.
- The manual's rule for adding an engine had again claimed less work than it takes, the same
  error that the audit found in version 1. It now lists the files.

### The Fomu

- The owner accepted the USB core of ulixxe/usb_cdc under its MIT licence and supplied a Fomu
  PVT. The four designs were built for it, with the LUT network of `model/lutnet_fomu` (640 and
  320 tables, 92.47 %) because the UPduino's does not fit beside the USB core. All four pass the
  board test on the Fomu, 10,000 of 10,000 images identical to the Lua models in every design and
  mode ([measurements/fomu.md](measurements/fomu.md)).
- The trial's simulation had passed, and the Fomu failed its first large transfer. The SPI
  filler had done two things besides carrying replies. It kept the next frame away while the
  chip answered, and it emptied the reply queue at a fixed rate. Over USB, frames arrived while
  the framer answered and were lost, and a queue that filled lost the checksum of a reply. The
  stream layer now holds bytes back until the framer can take them and a whole reply fits, and
  the testbench sends several frames in one transfer and fails without either rule.
- The filler had a third meaning on the PC's side. After a RUN it covers the program's run time,
  so the next image's writes reach an idle chip. Over USB they arrived while the program ran and
  were refused as busy. The PC now waits for the reply of a RUN that is followed by filler.
- The first testbench clock was written `1000/48`, an integer division. The simulated device
  ran 3.7 % fast, and a packet with a run of six ones failed its checksum. The fault had been in
  the trial too and did not show, because its frames happened to contain no such run.
- Radiant leaves warm boot disabled in the bitstream. The reboot bit was set and nothing
  happened, until the build set the option for the Fomu designs.
