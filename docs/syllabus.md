# Orrery: course outline

A course on the design of a neural-network accelerator, taught on four designs that run on one
small FPGA board. The textbook is the manual of this repository (`docs/Orrery_Manual.pdf`), the
practical work is its ten labs (`labs/`), and every number in both comes from a build, a
simulation or a measurement that the repository can repeat.

## For whom

Students who have had a first course in digital design and can read SystemVerilog. The
mathematics is at the level of a second-year engineering course, with sums and inequalities, a
little probability, and polynomials over two elements for the checksum. No knowledge of machine learning is
assumed beyond what a matrix product is.

## What a student needs

| Item | For |
|---|---|
| The repository and LuaJIT 2.1 | every lab |
| Lattice Radiant 2025.2.1, with the simulator it installs | labs 2, 3, 5, 6, 9 and 10, and the optional parts of labs 7 and 8 |
| An UPduino 3.0 board | the manual's chapter "On the board" and the second part of lab 10 |
| The Torch build of this repository | the optional part of lab 8, and training models |

A student without the board can do every checked part of every lab. The player
(`build/release`, see the quick start) runs a board with nothing installed.

## Units

The order is the order of the manual. Each unit names its chapters, the lab that goes with it,
and reading from the manual's bibliography. The proposed pace is one unit per week, with two
weeks each for units 6 and 8 and three for the capstone, which gives a term of fourteen weeks.

| Unit | Chapters of the manual | Lab | Reading |
|---:|---|---|---|
| 1 | Integer arithmetic for inference | 1, the accumulator bound of a layer | Jacob et al. 2018; Colbert et al. 2023 |
| 2 | Convolution in integers | 2, rescaling with a fixed-point multiplier | LeCun et al. 1998 |
| 3 | Binary networks; Networks of lookup tables | | Courbariaux et al. 2016; Ioffe and Szegedy 2015; Umuroglu et al. 2020; Petersen et al. 2022 |
| 4 | The chip and the board; Schedules and dataflows; Platform and engines | | Sze et al. 2017; Kung 1982; the data sheet of the chip |
| 5 | Patterns; The link; The memories; The sequencer and the boot loader | 5, a faster link | Ginosar 2011; Koopman and Chakravarty 2004 |
| 6 | Processing elements and the requantizer; the four engine chapters | 3, skipping the zeros; 4, two images in the convolution engine | Jouppi et al. 2017; Rastegari et al. 2016 |
| 7 | From source to bitstream; Timing | 6, the autopsy of a slow path | |
| 8 | Placement as a random experiment; Wires; Power and energy | 7, reading a seed sweep; 8, the order of a sum | Welch 1947; Landman and Russo 1971 |
| 9 | Simulation; Simulating the routed design; On the board | 9, faults in a small engine | |
| 10 | The whole book | 10, an engine of your own | |

Units 7 and 8 are the centre of the course. They treat a design as a physical object and ask
where its cells go, what a path consists of, why two builds of the same sources differ in speed,
when a design cannot be routed, and what it spends. Labs 6, 7 and 8 each end in a result that the build
tools decide, and labs 7 and 8 ask for a statistic before a conclusion.

## What the units are for

1. **Integers.** A layer computed in integers, the cost of rescaling by a shift, the bias of
   rounding, and a proof of the width that an accumulator needs.
2. **Convolution.** The same arithmetic with weights that are reused, a count of products and
   weights, and the proof that pooling may follow the rescaling.
3. **One bit.** A network whose weights are one bit, with its normalisation folded into
   thresholds, and a network whose neurons are truth tables, trained through a continuous
   extension of a Boolean function.
4. **The machine.** What the chip offers, the order in which a layer's products can be computed,
   the utilisation of a schedule, and the division of the design into a platform and engines.
5. **The platform.** Two clock domains, a framed protocol with a checksum, memories with rules
   that the simulation enforces, and a sequencer that runs a stored program.
6. **The engines.** One controller per kind of layer, all on the same eight multipliers and one
   requantizer, each with its clock count derived and then measured.
7. **Fitting and timing.** What the build tools do, what they report, how a slow path is read
   and shortened.
8. **Variation, wires and energy.** Fmax as a random variable, routability as a property of a
   netlist, and an estimate of power with its limits.
9. **Evidence.** What a test of the sources, of the routed netlist and of the board can each
   show.
10. **The capstone.** A new instruction from the interface definition to the board.

## Assessment

Each lab has a check, `luajit tools/lab.lua <number>`, and questions for a written report. The
check decides whether the work does what was asked. The report is where a student shows the
derivation, the measurement and the conclusion, and it carries the larger part of the grade in
the units on physical design.

The instructor's folder (`instructor/`) holds a solution for every lab and notes on what the
labs showed when they were tried. It is not part of the students' copy.
