# Tool flow

Every step is a command typed in the repository's folder. The tools are Lua scripts run by
LuaJIT, and Tcl scripts run by Radiant. No graphical tool is needed except the front end itself.

What has to be on the PC:

| Tool | Used for | Notes |
|---|---|---|
| Lattice Radiant 2025.2.1 | synthesis (Synplify Pro), place and route, simulation (Questa) | found under `C:\lscc\radiant`; set `ORRERY_RADIANT` if it is elsewhere |
| LuaJIT 2.1 | every `tools/*.lua` script and the host program | `luajit` must be on the PATH |
| LÖVE 11.5 | the front end (`love app`) and the player | only needed to run or package the front end |
| Torch 7 build in `third_party/torch7` | training and exporting models | see "Torch" below; not needed to build or test hardware |
| MiKTeX | the manual (`luajit manual/build.lua`) | per-user install |

The board needs the FTDI driver, which Windows installs by itself when the board is plugged in.

## Commands

| Step | Command | Result |
|---|---|---|
| Get the MNIST files | `luajit tools/get_mnist.lua` | `datasets/mnist`, checked against the published MD5 sums |
| Regenerate the interface package | `luajit tools/gen_spec.lua` | `rtl/pkg/orrery_pkg.sv`, `docs/spec/reference.md` and the manual's reference appendix from `spec/orrery.lua` |
| Build a bitstream | `luajit tools/build.lua npu` (or `npu_bnn`, `npu_cnn`, `lutnet`, `fomu_npu`, `fomu_bnn`, `fomu_cnn`, `fomu_lutnet`, `all`) | `build/<folder>/impl_1/<folder>_impl_1.bin` and its reports |
| Publish bitstreams | `luajit tools/build.lua all --publish` | copies to `bitstreams/` and records each one's source fingerprint in `BUILD_INFO.txt` |
| Are the bitstreams current | `luajit tools/check_bitstreams.lua` | names every bitstream that is older than its sources |
| Simulation regression | `luajit tools/regress.lua` (or with testbench names) | one PASS or FAIL line per run; 27 runs in about 20 minutes |
| One testbench | `luajit tools/sim.lua --top tb_x --lattice a.sv b.sv` | what the testbench printed |
| Post-route simulation | `luajit tools/sim_post.lua npu_cnn` (or `npu`, `npu_bnn`, `lutnet`) | a verdict on the routed netlist with its delays, recorded in `docs/measurements/postroute.lua` |
| Rates of the link | `luajit tools/link_margin.lua` | the link's testbench over SPI clocks and oscillator frequencies; `docs/measurements/link_margin.lua` |
| Placement-seed sweep | `luajit tools/seeds.lua --out build/seeds_x` | eight place-and-route runs per design, side by side, and their Fmax table |
| Build report | `luajit tools/report.lua --title "..."` | cells, timing, worst path and cells per module, as Markdown |
| Power estimate | `radiantc tools/power.tcl` | `docs/measurements/power.lua` |
| Results table | `luajit tools/results.lua --seeds build/seeds_x` | models, hardware, speed and energy side by side; `--readme README.md` writes the table into the README |
| Write a design to the board | `luajit host/cli.lua program npu` | UPduino: erase, program, read back and compare, restart. Fomu: load through Foboot and wait for the design's serial port |
| Test the board | `luajit host/cli.lua board-test` | all four designs, 10,000 images each, compared with the Lua models; `--record` writes `docs/measurements/board.lua` |
| Choose the board | `--board fomu` or `--board upduino` with any board command | without it, a UPduino if one is plugged in, else a Fomu |
| Fomu constraints | `luajit tools/fomu_pdc.lua` | `constraints/fomu_pvt_direct.pdc` and `fomu_pvt_wrap.pdc`: pins, clocks, and the four-clock paths of the USB core |
| Other board commands | `luajit host/cli.lua` | the list: `status`, `run`, `layers`, `echo`, `bench`, `memtest`, `flash-model`, `im2col` |
| Front end | `love app` | the window; `ORRERY_TOUR=<folder>` makes it test itself on the board, `ORRERY_THEME=light` or `dark` sets the theme it starts in |
| Player | `luajit tools/release.lua` | `build/release/Orrery` and its zip |
| Manual | `luajit manual/build.lua` | `build/manual/orrery.pdf` and `quickstart.pdf`; numbers, tables and code excerpts are regenerated first (`tools/manual_facts.lua`, `tools/model_facts.lua`, `tools/excerpt.lua`) |
| Labs | `luajit tools/lab.lua` (or with a number) | the list of labs, or the check of one; see `labs/README.md` |

Questa's licence allows one simulation at a time: the regression and a post-route simulation
cannot overlap. Builds and seed sweeps can run beside each other and beside a simulation, but a
design must not be rebuilt while a seed sweep is reading its mapped netlist.

## The bitstreams

The chip cannot hold all engines at once, so there are four designs, each built for two boards.
`tools/orrery.lua` has their source lists, and `tools/build.lua` builds from exactly those lists.

| Target | Top module | Build folder | Contains |
|---|---|---|---|
| `npu` | `npu_top` | `build/npu` | INT8 MATVEC engine with dual 8 x 8 mode, input staging, boot from flash |
| `npu_bnn` | `npu_bnn_top` | `build/npu_bnn` | XNOR-popcount engine |
| `npu_cnn` | `npu_cnn_top` | `build/npu_cnn` | CONV and MATVEC engines on the same eight processing elements |
| `lutnet` | `lutnet_top` | `build/lutnet_hw` | the LUT network of `model/lutnet_local`; no engine and no weight memory |
| `fomu_npu` | `fomu_npu_top` | `build/fomu_npu` | Fomu: as `npu`, without the boot loader, with the USB serial port |
| `fomu_bnn` | `fomu_bnn_top` | `build/fomu_bnn` | Fomu: as `npu_bnn`, with the USB serial port |
| `fomu_cnn` | `fomu_cnn_top` | `build/fomu_cnn` | Fomu: as `npu_cnn`, with the USB serial port |
| `fomu_lutnet` | `fomu_lutnet_top` | `build/fomu_lutnet` | Fomu: the smaller LUT network of `model/lutnet_fomu` (640 + 320 tables), with the USB serial port |

The Fomu designs use the device `iCE40UP5K-UWG30ITR` and two clocks: 48 MHz from the crystal for
the USB core and 24 MHz, half of it, for everything else. The USB core is `rtl/fomu/usb_cdc`
(MIT licence, see its README). Most of its registers change only once in four clocks of 48 MHz,
and the constraints give those paths four clocks. `tools/fomu_pdc.lua` lists them; a change of
the core needs the same check again.

A published bitstream carries a fingerprint of every file that went into it: the RTL, the
constraints, `scripts/build.tcl` and, for `lutnet`, the generated network. Editing one of them,
even a comment, marks the bitstream as out of date until it is built again. The regression
ends with that check.

A build is repeatable. The same sources give a file that differs only in the time of day in its
header comment, and a change that touches comments alone gives the same configuration data.
`build.lua --publish` compares the configuration data of each new bitstream with the one it
replaces and says whether the circuit changed. If it did not, what was verified on the board
still holds.

`scripts/build.tcl` deletes `build/<folder>` before it starts. A build fails with "permission
denied" if a shell or an Explorer window has that folder open.

## Simulation

`tools/regress.lua` holds the list of testbenches and their files. A testbench passes only if it
prints `TB_<NAME> PASS` and the simulator reported no error, so a failed assertion counts even
when the testbench's own checks are satisfied. The output of a failing run is kept in
`build/sim_<tb>.log`.

| Group | Testbenches | What they exercise |
|---|---|---|
| Parts | `tb_led`, `tb_orrery_pkg`, `tb_mac_acc`, `tb_mac_pair`, `tb_ram`, `tb_link` | the status light, the generated package, both kinds of processing element and the RAM modules on the vendor's models, the link. The link's testbench runs four times: at an SPI clock of 3 MHz, and at the PC's 5 MHz with the oscillator nominal, 10 % slow and 10 % fast |
| Engines | `tb_eng_argmax`, `tb_eng_matvec`, `tb_eng_matvec_pair`, `tb_eng_conv`, `tb_eng_conv_pair`, `tb_eng_bnn` | one engine at the engine port, with random layers and illegal operands |
| Core | `tb_mem`, `tb_seq`, `tb_boot`, `tb_mlp`, `tb_cnn`, `tb_bnn`, `tb_lutnet` | the whole core through the link, with the exported models and MNIST images |
| Pins | `tb_post_npu`, `tb_post_cnn`, `tb_post_bnn`, `tb_post_lutnet` | a whole bitstream through its pins; the same files run on the routed netlists |

The Lattice primitives (block RAM, SPRAM, MAC16, oscillator) come from `iCE40UP`, the precompiled
library that Radiant's Questa knows by name. Compiling the models from source does not work for
this project: one of them uses `do` as a name, which SystemVerilog reserves, and a routed
netlist compiled that way exceeds what this edition of Questa accepts.

`tools/sim_post.lua` runs a pin-level testbench on the placed and routed netlist with its delays.
`tools/post_check.lua` then decides whether the run counts; its header explains which messages of
such a run are expected and which are not.

## Models

Training and exporting need the Torch build (next section). The exported files are in the
repository, so none of this is needed to build or test the hardware.

```
luajit tools/torch.lua sw/lua/train_mlp.lua 15           float MLP -> model/mlp/float.t7
luajit tools/torch.lua sw/lua/quantize_mlp.lua           INT8 export, program, flash image, golden predictions
luajit tools/torch.lua sw/lua/train_bnn.lua 15           binarized MLP -> model/bnn   ("export" writes it again without training)
luajit tools/torch.lua sw/lua/train_cnn.lua 8            CNN -> model/cnn             ("export" writes it again without training)
luajit tools/torch.lua sw/lua/train_lutnet.lua 20 model/lutnet_local local
luajit tools/lutnet_input.lua model/lutnet_local         the rectangle of pixels the LUT network reads
luajit tools/torch.lua sw/lua/train_lutnet.lua 20 model/lutnet_fomu local n1=640 n2=320 w2=30
luajit tools/lutnet_input.lua model/lutnet_fomu          the smaller network of the Fomu, the same way
luajit tools/torch.lua sw/tests/check_goldens.lua        the exported integer models, recomputed with Torch, against the golden files
luajit host/cli.lua check-models                         the host's plain-Lua reference models against the same golden files (no Torch)
```

`tools/acc_bound.lua` proves the accumulator width a model needs. The exporters write it to the
manifest, and both the host and the boot loader refuse a model that needs more bits than the
chip has.

The LUT network is built as logic, so a new network means a new bitstream. To try a variant
without touching the published one, build it into its own folder and sweep its seeds:

```
luajit tools/torch.lua sw/lua/train_lutnet.lua 20 build/lutx/w16 local w2=16
luajit tools/lutnet_input.lua build/lutx/w16
luajit tools/build.lua lutnet --model build/lutx/w16 --as lutx_w16 --map-only
luajit tools/seeds.lua --out build/seeds_lutx --designs lutx_w16
luajit tools/lutnet_report.lua w16
```

## Torch

The project pins its own Torch build: `third_party/torch7`, a clone of the owner's fork at
commit `24e0117`, which adds 64-bit integer tensors and integer shifts. It is built once, with
the gcc of MSYS2 (UCRT64) and cmake:

```
git clone https://github.com/MichaelLT38/torch7.git third_party/torch7
git -C third_party/torch7 checkout 24e0117
cmake -S third_party/torch7 -B third_party/torch7/build -G "MinGW Makefiles" -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=gcc -DLUA=<path to luajit.exe>
cmake --build third_party/torch7/build -j 8
```

`tools/torch.lua` sets the search paths for that build and starts a script with it.
`sw/tests/check_torch_needs.lua` checks that a Torch build has what the project uses.

## Reports worth reading after a build

| File in `build/<folder>/impl_1/` | Contents |
|---|---|
| `<folder>_impl_1.srr` | Synplify's log. Read the `@W` and `@N` lines for the project's own files; the library files produce many that do not matter. `FX107` means Synplify inferred a RAM, and the build tool refuses the result. |
| `<folder>_impl_1.mrp` | map: cells, DSP blocks, block RAMs, dropped constraints |
| `<folder>_impl_1.par` | place and route: unrouted connections, one line per placement pass |
| `<folder>_impl_1.twr` | timing: errors, Fmax under "Actual (all paths)", the slowest paths in detail |
| `<folder>_impl_1.areasrr` | cells per module |

`tools/report.lua` reads all of them, so that no number in a document is copied by hand.

## Learned the hard way

1. **The Lattice programmer does not work with this board.** Neither `pgrcmd` nor the Radiant
   Programmer can open its FT232H, whose USB serial number is blank, and `pgrcmd` reports
   "Operation: successful" in 0 seconds without writing anything. The host library writes the
   flash through FTDI's D2XX driver and reads every byte back.
2. **Device string:** `-dev iCE40UP5K-SG48I -performance "High-Performance_1.2V"`.
3. **The clock constraint must name a net that exists after mapping.** With a wrapper top the
   clock net is `u_top/clk`. A constraint on a name that matches nothing is dropped with a
   warning, and the tool then uses its own, slower default. `tools/report.lua` shows the number
   of dropped constraints.
4. **One Fmax value is one sample.** It moves by a megahertz or more with the placement seed.
   Compare two versions of a design with `tools/seeds.lua` and `tools/report.lua --against`.
5. **Synplify infers RAMs from registers on its own**, and such a RAM reads and writes one
   address in every clock, which the block RAM does not define (`rtl/mem/ram_dp.sv`). The build
   tool refuses a design with an inferred RAM.
6. **Questa's licence** is the file `license/license.dat` in Radiant's folder
   (`SALT_LICENSE_SERVER`); the tools set it. Concurrent assertions are fully evaluated in this
   edition.
7. **A timing check at the first clock edge of a post-route simulation** can leave a flip-flop
   unknown for the whole run. `tools/sim_post.lua` runs with `+no_notifier` for that reason.
8. **backanno does not print the RGB driver's current settings**, although they are in the
   bitstream. Judge hard-IP settings by comparing bitstreams.
9. **cmd.exe removes the first and the last quote** of a command line that begins with a quote.
   `tools/orrery.lua` wraps every command it starts in one more pair for that reason.
10. **The link has a highest rate, and a testbench at one rate does not find it.** MISO changes
    two to three clocks after a rising edge of SCK, so a bit must last more than three clocks of
    the chip. The PC uses 5 MHz. The regression runs the link at that rate with the oscillator
    at both ends of its tolerance, and `tools/link_margin.lua` shows where it stops working.
11. **The flow stops before the bitstream when timing fails.** Radiant's script ends after place
    and route with "Stop the flow due to there's a timing error". The timing report is written,
    and a bitstream is not.
12. **In a Git Bash shell, `tar` is GNU tar,** which cannot write a zip file and writes a tar
    archive under the name it is given. A player built that way does not start, because LÖVE
    finds no application in `Orrery.exe`. `tools/release.lua` calls Windows' own `tar.exe` by its
    full path and checks that both archives are zip files.
13. **A Fomu starts Foboot, not the design, after power-up.** The flash keeps Foboot at its
    start and the design at 0x40000. `host/orrery/dfu.lua` writes the design and Foboot starts it.
    Foboot looks for the iCE40 sync word only at word-aligned offsets of the first 128 bytes and
    otherwise jumps into the image as RISC-V code, which hangs the Fomu until it is unplugged.
    Radiant's header puts the word at offset 71, so the host replaces the header by an empty one.
14. **A testbench clock written as `1000/48` is 20 ns.** Verilog divides integers. The USB testbench
    ran its device at 50 MHz against a host at 12.05 Mbit/s, and a packet with a run of six ones
    was lost to a CRC error. `tb/fomu/tb_fomu.sv` derives the clock from the host model's bit time.
15. **On a byte stream the design must hold its input back.** On SPI the PC's zero filler keeps
    the next frame away while the chip answers. Over USB the frames arrive back to back, and of
    two READs of 255 bytes sent in one transfer to a Fomu, the second was lost while the first was
    answered. `rtl/link/stream_phy.sv` takes a byte only while the framer can receive it and the
    reply queue has room, and `tb_fomu` sends two READs in one transfer.
16. **Radiant builds a bitstream with warm boot disabled.** A design with a `WARMBOOT` block then
    keeps running when the block is triggered. The strategy option `bit_enable_warmboot` ("Enable
    Warm Boot") turns it on; `tools/build.lua` sets it for the Fomu designs, which return to Foboot
    through that block.
