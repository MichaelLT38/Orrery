# Lab 5: A faster link

Read first: the manual's chapter "The link", in particular its sections on synchronisers and on
the rate that the link allows.

The physical layer of the link samples SCK and MOSI with the chip's clock. It needs several
clocks of the chip for every bit on the wire, and the manual shows where the limit is: MISO
changes two to three clocks after a rising edge of SCK, so a bit must last more than three
clocks. The PC uses 5 MHz. Images cross the link more slowly than the chip classifies them, so
the link sets the rate of the whole system.

In this lab you rebuild the physical layer so that SCK is a clock. The shift registers then run
at the rate of the wire, whatever it is, and only whole bytes cross between the two clocks.

## The design problem

With SCK as a clock, the module has two clock domains, and nothing is known about the phase
between them. Every signal that one domain reads from the other needs a reason why it is
stable at the moment it is read. There are four such crossings.

| Crossing | Direction | Kind |
|---|---|---|
| a received byte, and the news that it is there | SCK to chip | eight bits and an event |
| the sync word has been found | SCK to chip | an event |
| the next byte to send | chip to SCK | eight bits, read at one moment per byte |
| `hunt` | chip to SCK | a level |

Three patterns answer the question. A level is passed through two flip-flops of the reading
domain (the manual's section on synchronisers). An event is turned into a level that changes
once per event, the level is synchronised, and the reading domain looks for a change. A word of
several bits is put into a register that holds still, and an event tells the reader when to
take it. By the time the event has been synchronised, the word has been stable for long enough.
For the third crossing of the table the reader is the SCK domain, which reads at a moment that
the chip cannot see directly. Decide when the chip may change the word, and how it knows.

## What is provided

| File | Contents |
|---|---|
| `spi_phy.sv` | the physical layer as it is in the design (`rtl/link/spi_phy.sv`), to rebuild |
| `lab.lua` | the check |

The ports of the module stay as they are, and so does everything the other modules of the link
see of it: `sync_found` and `rx_valid` are high for one clock of the chip, `rx_byte` is valid
with `rx_valid`, a sync word is looked for only while `hunt` is high, a byte is taken from the
reply queue with `tx_pop` and arrives at `tx_dout` one clock later, and MISO is driven as the
comment at the top of the file describes. Read `rtl/link/link_core.sv` and the comment at the
top of `rtl/link/link_framer.sv` before you start.

The testbench is the one of the design, `tb/link/tb_link.sv`. The PC of the testbench changes
MOSI at the falling edge of SCK and reads MISO at the rising edge.

## Task

1. Rebuild `spi_phy.sv` in this folder so that MOSI is taken at the rising edge of SCK and MISO
   changes at its falling edge.
2. Make the link's testbench pass at an SPI clock of 10 MHz with the oscillator at 24 MHz, at
   21.6 MHz and at 26.4 MHz, and at an SPI clock of 1 MHz.

## Check

```
luajit tools/lab.lua 5
```

It needs the simulator that comes with Radiant and takes several minutes. As handed out, the
module passes at 1 MHz and fails at 10 MHz. To run the testbench once at a rate of your choice
while you work:

```
luajit tools/lab.lua 5 --plus +SCK_MHZ=15
```

runs the four pairs of the check with your rate in place of theirs.

## Questions for the report

1. For each of the four crossings, state why the signal is stable when it is read, and the
   condition on the two clock rates under which your argument holds. Give the highest SPI clock
   that your module allows with the oscillator 10 % slow, from that argument, and compare it
   with what the simulation shows.
2. The framer was written for a link in which a byte lasts more than 30 clocks. Find the
   statement in the comment at the top of `rtl/link/link_framer.sv` that limits the rate of
   your link, and give the limit in megahertz.
3. In the chip, SCK arrives at a pin that has no connection to a global clock network. State
   what the build tools need to be told about the second clock and about the paths between the
   two clocks, and what the timing report can and cannot say about the crossings.
4. The reset of the module is asserted and released without regard to SCK. Explain why this is
   harmless here, and name the condition on the PC's behaviour that makes it so.
5. At 10 MHz the link carries twice the bytes per second. Using the manual's table of speeds,
   estimate the images per second through the link for the design `npu` in its streaming mode,
   and name what limits the rate after this change.
