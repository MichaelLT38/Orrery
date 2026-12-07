# The designs on a Fomu PVT

2026-12-01. The four designs built for a Fomu PVT and tested on one.

## The board

A Fomu PVT carries the same iCE40UP5K as the UPduino, in the 30-ball package, with a 48 MHz
crystal, a flash chip and an RGB LED, inside a case that fits into a USB socket. Its USB connector
is wired to the FPGA. The flash holds the Fomu's boot loader, Foboot, which starts at power-up and
takes a design over USB (DFU) into the flash from 0x40000.

The Fomu designs differ from the UPduino designs in four ways.

- A USB serial port in the fabric: the core of ulixxe/usb_cdc (MIT licence, `rtl/fomu/usb_cdc`),
  with the stream layer `rtl/link/stream_phy.sv` between it and the framer.
- Two clocks: 48 MHz from the crystal for the USB core, 24 MHz (half of it) for the rest.
- No boot loader for a model, because the flash belongs to Foboot. The PC loads every model over
  USB. A bit of CONTROL (contract 2.1) starts Foboot again by a warm boot, so the PC can load
  another design without the Fomu being unplugged.
- The LUT network of `model/lutnet_fomu`, with 640 and 320 tables in its two layers. The UPduino's
  network (1,024 and 500) used 105 % of the cells beside the USB core in the trial.

## Results

Builds of 2026-12-01, placement seed 1, slow corner at 100 °C (`bitstreams/BUILD_INFO.txt`). Board
test: `luajit host/cli.lua board-test --board fomu --record docs/measurements/board_fomu.lua`, 18
of 18 checks passed.

| Design | LUT4 | Share | LUT4 on the UPduino | Fmax 48 MHz clock | Fmax 24 MHz clock | Identical to Lua | Accuracy | Images/s on the Fomu | On the UPduino |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `fomu_npu` | 4,644 | 88 % | 3,984 | 51.4 MHz | 29.7 MHz | 10,000 of 10,000 | 97.58 % | 347 | 536 |
| `fomu_cnn` | 4,739 | 90 % | 3,556 | 54.5 MHz | 28.8 MHz | 10,000 of 10,000 | 96.67 % | 332 | 496 |
| `fomu_bnn` | 4,352 | 82 % | 3,173 | 56.3 MHz | 31.1 MHz | 10,000 of 10,000 | 95.48 % | 1,656 | 1,998 |
| `fomu_lutnet` | 4,500 | 85 % | 4,249 | 52.3 MHz | 29.8 MHz | 10,000 of 10,000 | 92.47 % | 2,505 | 4,702 |

`fomu_npu` also passed its other three modes on all 10,000 images: two images per run (372
images/s), 16-bit accumulators (372 images/s, 12.74 % as on the UPduino, where the accumulators
overflow on purpose) and streaming (388 images/s). The layer-by-layer check found no difference in
200 images of `fomu_npu`, `fomu_cnn` and `fomu_bnn`. The clocks per image are those of the UPduino
designs, because the engines are the same.

The USB core adds about 1,180 LUT4s (`fomu_bnn` against `npu_bnn`). `fomu_npu` adds less, because
it has no boot loader, and `fomu_lutnet` least, because its network is smaller.

The link through USB: 128 KB written in 0.42 s and read in 0.44 s (about 300 KB/s each way, the
memory test), and 226 KB/s of ECHO payload in both directions at once. Through the UPduino's FT232H
at 5 MHz the wire carries 625,000 bytes per second, so one image per run is slower on the Fomu.
Loading a design through Foboot takes 4.1 s, and switching designs through the reboot bit 4.6 s.

## Flow control

The simulation of the trial passed, and the Fomu failed its first large transfer. The testbench
had sent one frame at a time and waited for each reply, so two cases did not occur.

1. **A frame arrived while the framer was answering.** On SPI the PC sends zeros after a frame
   until the reply is complete, so the next frame comes later. Over USB the frames follow each
   other, and of two READs of 255 bytes in one transfer the second was lost. `stream_phy` now
   takes a byte only while the framer is idle or in the middle of a frame (`rx_open`), and the
   USB core refuses further data (NAK) until then.
2. **The reply queue filled.** The framer waits for room before each READ data byte and drops a
   header or checksum byte that meets a full queue. On SPI the PC's zeros empty the queue at a
   fixed rate, and it never fills. Over USB, three READs of 255 bytes in one transfer lost the
   checksum of the third reply. The stream designs build the queue with ROOM = 260 (`link_core`),
   and `stream_phy` takes a byte only while a whole reply, at most 259 bytes, fits.

The PC has two rules of its own (`host/orrery/fomu.lua`). It keeps at most 1.5 KB of replies on
their way, and a RUN followed by zeros is a barrier: the PC waits for its reply before sending
more, because on SPI those zeros covered the program's run time, and a frame that reached a
running program's buffers would be refused (ERR BUSY). A RUN followed at once by another frame,
as in streaming, does not wait. At most two RUNs are unanswered.

`tb_fomu` sends two and three READs in one transfer. With either rule of the design removed, it
fails as the board did: the second frame lost, or 611 of 612 reply bytes.

## Warm boot

The first build with the reboot bit kept running after the bit was set. Radiant writes bitstreams
with "Enable Warm Boot" off, and the chip then ignores its WARMBOOT block. `tools/build.lua` sets
the strategy option `bit_enable_warmboot` for the Fomu designs, and the bitstream step runs with
`-warmboot`.

## The light

The Fomu's LED is inside the case. It is lit all the time at 4 mA per colour (half-current mode,
as in the Fomu project's examples), where the UPduino's open LED is lit 6 % of the time at 2 mA.
The colours mean the same: blue when idle, red while computing, green when a result is ready. The
PVT wires green to RGB0, red to RGB1 and blue to RGB2, as in Foboot (`hw/rtl/sbled.py`) and the
Fomu workshop, which also use 4 mA in half-current mode. The owner confirmed the sequence on the
board.

Once the red stayed dark, both in the 0.4 s of computing and as a steady colour set through
CONTROL, while green and blue lit. Some minutes later the same steady red lit, with no change to
the design, the bitstream or the register. The cause is not known.

## What is not known

- The variation over placement seeds. Each figure above is one build. `fomu_cnn` uses 90 % of the
  cells.
- Other Fomus and other PCs. One Fomu PVT on one PC with Windows 11 was tested.
- Whether Windows binds the WinUSB driver to Foboot by itself. On the PC of the test it had been
  installed with Zadig (libwdi).
- Why the red LED stayed dark once (see "The light").

## Open for the owner

The designs use the USB IDs 1209:0001 of pid.codes, which are for testing only. pid.codes gives
product IDs to open-source projects without charge.
