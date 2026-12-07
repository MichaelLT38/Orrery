# Orrery contract, version 2.1

Status: **version 2.0 approved by the owner on 2026-11-26**, with the six decisions of section 8
as proposed, and built in full since step 4b of the roadmap. The bitstreams, the Lua host and the
testbenches speak version 2. Section 10 lists what was added while building it; the owner has
not reviewed those points yet. Version 2.1 (section 11) adds one bit for the Fomu designs.

This document explains the version 2 interface and the reason for each choice. The exact numbers
are in [reference.md](reference.md), which is generated from [`spec/orrery.lua`](../../spec/orrery.lua).
The same file generates the SystemVerilog package `rtl/pkg/orrery_pkg.sv`, and the Lua host code
loads it directly. A testbench (`tb/pkg/tb_orrery_pkg.sv`) checks the generated package.

Section 8 lists the points where I would like a decision.

## 1. What changes from version 1

| Area | Version 1 | Version 2 | Reason |
|---|---|---|---|
| Definition | written out by hand in six places | one Lua file, everything else generated | one source of truth |
| Byte order | mixed: addresses, results and operands big-endian; memory contents little-endian | little-endian everywhere | one rule to remember; matches the host |
| Frame integrity | none | CRC-8 on every frame and reply | a corrupted RUN can no longer execute |
| Commands | 9 (ECHO, ID, STATUS, LED, MEM_WRITE, MEM_READ, DOT, MATVEC, RUN) | 4 (ECHO, WRITE, READ, RUN) plus the ERR reply | ID, STATUS and LED become registers; single layers run as two-instruction programs |
| Addresses | 3-bit `mem_id` (all 8 used) plus an address | one flat 24-bit address, 4-bit region field (9 of 16 used) | room to grow; staging gets its own region |
| Registers | 8 words; word 7 packs status, capabilities and self-test counts | 16 words: ID, VERSION, CAPS, STATUS, SELFTEST, RESULT, CYCLES, counters, CONTROL | every field has room; the host can poll |
| RUN | blocking, or asynchronous with a flag | one behaviour: the reply comes when the program halts | simpler framer; streaming is the normal case |
| Host access during a run | writes silently dropped (except staging) | refused with ERR BUSY | no silent failure |
| Instruction operands | flag byte full; source and destination packed into it | flags, source and destination have a byte each; same byte position in every instruction | room for new flags; easier to read in a hex dump |
| ARGMAX | executed inside the sequencer | an engine like the others | the sequencer has no instruction-specific logic |
| Bias and rounding | added by a 34-bit adder in the requantizer | accumulator starts at bias + rounding constant | removes the adder and one pipeline stage |
| Accumulator width | 32 bits, assumed sufficient | checked: the compiler proves a bound and the chip reports its width | no overflow by construction |
| BNN thresholds | bias only | batch normalisation folded in by the compiler | better accuracy at no hardware cost |

## 2. Host link

```
frame (PC to FPGA):   A5 C3   cmd   len   payload[len]   crc
reply (FPGA to PC):   5A      cmd   len   body[len]      crc
```

The board gives the link no chip-select line (it belongs to the flash) and no spare wire for a
"ready" signal. Framing therefore stays in-band: the FPGA hunts for the sync word at any bit offset,
as in version 1.

**Checksum.** CRC-8 with polynomial 0x07 over `cmd`, `len` and the payload. The FPGA checks it at
the end of the frame.

- RUN and READ act only after the CRC has matched.
- WRITE stores bytes as they arrive, because the chip has no room to buffer a 252-byte payload. If
  the CRC fails, the reply is ERR CRC and the PC sends the frame again. Writing the same bytes
  twice is harmless.
- Replies carry a CRC as well, so the PC can detect a corrupted reply.

Expected cost: about 40 logic cells for the two CRC registers. Removing the 64-bit parameter and
reply registers of version 1 saves more than that.

**Commands.** ECHO, WRITE, READ and RUN. A refused frame gets the reply ERR with a one-byte code.
The identity, the frame counters and the LED colour are registers now, read and written with READ
and WRITE. To run a single layer, the PC writes a two-instruction program (the layer, then HALT)
and sends RUN. The direct MATVEC and DOT commands are gone.

**RUN.** The frame ends at once. The reply is sent when the program halts, and its body is the
RESULT and CYCLES registers. While the program runs the PC may send other frames:

- WRITE to the staging region (the next image);
- READ of the registers;
- ECHO;
- one more RUN, which waits until the current program has finished.

Anything else is refused with ERR BUSY. The PC keeps the clock running until the reply arrives,
by sending the next frames or idle bytes.

## 3. Address map

One flat 24-bit byte address. Bits [20:17] select one of 16 regions, so the decoder is a 4-bit
compare, the same cost as the old `mem_id`. Nine regions are defined: weights, activation buffers
A and B, input staging, parameters, trace, program, bit buffers and registers. Every region size
is a power of two. The link's check that an access stays inside its region relies on this (an
access is past the end when an upper bit of its last offset is set), and the generator refuses
a definition that breaks it.

- **STAGE** is its own region instead of an alias inside buffer A. It is the only memory the PC
  may write while a program runs.
- **TRACE** (the old "accumulator dump") is read-only for the PC.
- **PARAMS** (the old "bias" memory) holds one signed 32-bit word per output. Its meaning depends
  on the instruction that reads it (section 5).
- On the LUT-network bitstream the same addresses are used where they apply: the input image is
  written to BITS, the ten scores are read from TRACE, and the registers are at REGS.

## 4. Registers

Sixteen 32-bit words. ID reads as the ASCII bytes "ORRY". VERSION holds the contract version.
CAPS says which engines the bitstream contains, how many processing elements it has and how wide
its accumulators are. STATUS, SELFTEST, RESULT and CYCLES describe the current state and the last
program. Seven counters and the link's frame and error counts follow. CONTROL is the only writable
register. It sets the idle colour of the status light and, from version 2.1, asks a Fomu design
to start the board's boot loader.

A host that does not want to wait for a RUN reply can poll STATUS.running and then read RESULT.

## 5. Arithmetic

### INT8 layers (MATVEC and CONV)

For each output `o`:

```
acc = param[o] + sum over i of w[o][i] * x[i]        exact integer arithmetic
y   = saturate to -128..127 ( acc >> shift )         arithmetic shift, rounds toward minus infinity
y   = max(y, 0)                                       only if the relu flag is set
```

`param[o]` is the accumulator's start value. The compiler sets it to

```
param[o] = bias[o] + 2^(shift - 1)        for shift >= 1
param[o] = bias[o]                        for shift = 0
```

so the shift rounds to nearest (halves round up), as in version 1. The result is the same integer
as before; only where the addition happens has moved. TRACE now holds the final accumulator,
which includes `param[o]`.

**Accumulator width.** Let `X` be the largest magnitude an input can take: 127 for the image and
for outputs of a ReLU layer, 128 otherwise. Then for every prefix of the sum

```
|acc| <= |param[o]| + X * sum over i of |w[o][i]|  =  B[o]
```

The compiler computes `B[o]` from the exported weights for every output. The model needs
`1 + ceil(log2(max B + 1))` bits. That number is stored in the flash image header and in the
model's manifest. The chip reports its accumulator width in CAPS. The host refuses to load a model
that needs more bits than the chip has, and the compiler refuses to export one that needs more
than 32.

For the version 1 MLP the three figures are:

| | Largest magnitude | Signed bits |
|---|---:|---:|
| Knowing only the layer shape (784 inputs, weights and inputs up to 127) | 12,645,136 | 25 |
| Bound `B` from the exported weights (layer 1, output 28) | 1,360,951 | 22 |
| Largest sum seen on the 10,000 test images, start value included | 301,906 | 20 |

The design uses the middle figure: it is a guarantee, and it is 10 bits narrower than the 32-bit
accumulators of version 1.

The `acc16` flag stays. It makes the requantizer see the accumulator modulo 2^16 and exists to
show what 16-bit accumulators would do.

### Binarized layers (BNN)

Bits store +1 as 1 and -1 as 0. For a neuron with `N` inputs, `pc` = popcount(XNOR(weights,
inputs)) and the ±1 dot product is `a = 2 pc - N`.

- Hidden layer: output bit = (`pc >= T`).
- Output layer: score = `2 pc + B`; the result is the index of the largest score, lowest index
  first on a tie.

With batch normalisation the neuron computes `z = g (a - m) / s + b` and outputs 1 when `z >= 0`.
Write `t = m - b s / g`. For `g > 0` the test is `a >= t`, so `T = ceil((N + t) / 2)`. For `g < 0`
the comparison reverses to `a <= t`. The compiler then inverts the neuron's own weights, which
turns `a` into `-a`, and stores `T = ceil((N - t) / 2)`. The hardware always evaluates `pc >= T`.

Rows are 64 bits. Unused input positions hold 1 and the matching weight bits hold 1, so each
adds 1 to the popcount. Thresholds and biases include that offset.

### Unchanged

- Inputs: INT8 image = pixel >> 1; binary image = (pixel >= 128).
- ARGMAX: signed 8-bit maximum, lowest index wins a tie.
- The LUT network: the trained truth tables are the circuit.

## 6. Instruction set

An instruction is 16 bytes and byte 0 is the opcode, as before. The operand bytes now sit at the
same position in every instruction: flags at byte 1, source at 2, destination at 3, shift at 4,
sizes at 5 and 6, weight row at 7 and 8, a count at 9, parameter index at 10 and 11. Bytes 12 to
15 are reserved.

The sequencer fetches bytes 0 to 11, looks only at the opcode, and hands the operand bytes to the
engine named by it. Each engine lays its own generated struct (`op_matvec_t`, `op_conv_t`, and so
on) over those bytes.

Opcodes are unchanged: HALT 0, MATVEC 1, ARGMAX 2, BNN 3, CONV 4.

## 7. Engine port (inside the chip)

This is the interface that lets an engine be added without editing the platform. It is not
visible to the PC. It is two packed structs, defined with its rules in `rtl/npu/eng_pkg.sv`.

**Platform to engine**

- `start` for one clock, with the operand bytes of the instruction.
- Read data from each memory, valid one clock after the address: a 64-bit weight row, a byte from
  each activation buffer, a 32-bit parameter word, a 64-bit bit-buffer row.
- The requantizer's output: valid, lane, the INT8 value and the sum it was made from.

**Engine to platform**

- `busy`, `done` for one clock, and an optional 16-bit result.
- Memory requests: weight row; activation address and buffer; parameter index; one activation
  write; one trace write; bit-buffer read and write.
- Drive for the processing elements: per element a load request, an enable and the two operands.
- A requantizer request: valid, lane, shift, relu, acc16.

**Rules**

1. The platform combines the engines' responses with OR gates. Version 1 used priority chains
   keyed on the busy flags. Each engine declares the fields it drives, and the platform forces an
   idle engine to zero only on fields that another engine of the same bitstream drives too. A
   bitstream with one engine therefore pays nothing for the combining.
2. An idle engine asserts no strobe. The sequencer starts one engine at a time, and an assertion
   checks that at most one is busy.
3. Every memory read takes one clock. Every engine pipeline is built on that.
4. A bitstream leaves an engine out by not instantiating it. One "null engine" answers `done` for
   any opcode that has no engine, so a program cannot hang.
5. A processing element computes one sum at a time: a start value plus products. A load request
   starts a new sum and names its start value by parameter index. A requantizer request hands a
   finished sum over, and the value comes back three clocks later. An engine leaves one clock
   without an operand before a load. These timings are the same for both kinds of processing
   element, so an engine does not know which kind it drives:
   - `mac_acc`: one MAC16 using its own multiplier and 32-bit accumulator, loaded with the start
     value. No logic cells in the arithmetic. Used when the bitstream has no dual 8x8 mode.
   - `mac_pair`: one MAC16 as two 8x8 multipliers with two accumulators built from logic cells.
     They are cleared, and the requantizer adds the start value.

## 8. Decisions I would like from you

1. **Direct MATVEC and DOT commands are removed.** Single layers run as two-instruction programs.
   The single-lane DOT engine, which exists only in simulation today, leaves the main design. It
   could return as the starting point of a lab.
2. **RUN has one behaviour** (reply when the program halts). Version 1's blocking mode goes away.
3. **CRC-8.** Alternatives are no checksum (version 1) or CRC-16 (stronger, about twice the cells).
4. **Dual 8x8 stays in the default `npu` bitstream.** In that mode the accumulators must be in
   logic cells, because the DSP's own halves are 16 bits wide. The other INT8 build (`npu_cnn`)
   would use the DSP's 32-bit accumulator.
5. **The LED colour moves to a register.** The LED command goes away.
6. **Version 1 models and tools stop working with version 2 bitstreams.** The byte order and the
   maps change, so the Lua exporters regenerate every model file.

## 9. Flash model image

The image at flash address 0x100000 keeps its layout: a 32-byte header, then weights, parameters,
program and self-test records. The header is little-endian, starts with "ORRM", and gains the
contract version, the accumulator width the model needs and the test image size.

## 10. Added while building step 4b

These points were not in the draft the owner approved. Each closes a case the draft left open.
They are in `spec/orrery.lua` and therefore in the generated reference.

1. **A reply for every frame, also for ECHO.** ECHO sends its reply while the payload arrives, so
   it cannot become an ERR when the CRC at the end is wrong. In that case the reply's own CRC
   byte is inverted, and the PC rejects the reply. Error precedence is CRC, COMMAND, ADDRESS, BUSY.
2. **Registers are read as whole words.** A register is captured when its first byte is read and
   the other three bytes come from that copy, so a running counter is never seen half-updated.
   An access to REGS must start at a multiple of 4.
3. **An access is checked as a whole.** First and last byte must lie in one region that the
   bitstream contains, the region must be readable or writable, and live if a RUN is outstanding.
   A WRITE that fails this check stores nothing.
4. **A program that cannot finish says why.** RESULT is `0xFFFFFFFF` after an opcode that is not
   defined or whose engine the bitstream lacks, `0xFFFFFFFE` after 32 instructions without a HALT,
   and `0xFFFFFFFD` when an engine refused its operands.
5. **Engines refuse illegal operands** and write nothing. The reference lists them under each
   instruction. They are buffer ids that do not exist, a source equal to the destination, shifts
   above 31, sizes outside the engine's range, and parameter indices past the end of PARAMS.
6. **CONV works without the pool flag.** The draft defined the flag and the engine ignored it.
7. **The boot loader refuses a model it cannot run.** That is an image with a wrong magic, one
   made for another major version of the contract, or a model that needs wider accumulators than
   the bitstream has. STATUS.boot then reads 2.
8. **The LUT-network bitstream** implements ID, VERSION, CAPS, STATUS, RESULT, CYCLES, UPTIME,
   RUNS, LINK_FRAMES and CONTROL. Its other registers read as zero, and its input bits cannot be
   read back.
9. **The PC writes only the staging bank that is not in use.** A program reads the bank named in
   its RUN command, and the PC may fill the other bank in the meantime. If the PC writes into the
   bank that a running program reads, the program can read wrong input bytes. The hardware
   cannot make that case safe: a block RAM defines no read data for a row that is written in the
   same clock (`rtl/mem/ram_dp.sv`). The Lua host alternates the banks.

## 11. Version 2.1: the Fomu

2026-12-01. The designs also run on a Fomu PVT, whose iCE40UP5K is reached through its own USB
port and not through an FTDI chip. Two things changed, and only one of them in the contract.

1. **CONTROL.reboot (bit 3).** Writing 1 makes a Fomu design start the Fomu's boot loader,
   Foboot, by a warm boot to image 0, about 11 ms after the write, so that the reply still
   reaches the PC. The PC can then load another design. The UPduino designs store the bit and
   ignore it. A host and a boot loader check only the major version, so a 2.0 host works with a
   2.1 bitstream and the reverse.
2. **The link over a byte stream.** On a Fomu the frames and replies travel as the data of a USB
   serial port (`rtl/link/stream_phy.sv`). The format of frames and replies is unchanged. The PC
   sends no filler: the frames follow each other, and the design takes a byte only while the
   framer can receive it and the reply queue has room for 12 more bytes. Otherwise USB refuses the
   data until it can. On SPI the filler keeps the next frame away while a reply is made; on a
   stream nothing else would. The PC still counts one reply per frame and keeps at most 1.5 KB of
   replies on their way (`host/orrery/fomu.lua`).
