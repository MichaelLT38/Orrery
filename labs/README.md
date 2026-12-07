# Labs

Ten labs on the designs of this repository. Each lab is a folder with a handout (`README.md`),
the files to complete, the files that are provided, and a check. The manual's chapter "The labs"
describes them, and the handout of each lab names the chapters to read first.

```
luajit tools/lab.lua            lists the labs
luajit tools/lab.lua 3          checks lab 3 as it is in its folder
```

The check works on a copy of the folder in `build/lab_NN` and prints `PASS`, or `FAIL` with the
first thing that was wrong. When a simulation failed it names the log.

| Lab | Folder | You build | Needs |
|---:|---|---|---|
| 1 | `01-accumulator-bound` | the function that proves the width of a model's accumulators | LuaJIT |
| 2 | `02-fixed-point-rescale` | a multiplier from shifts and additions, with rounding and saturation | simulator |
| 3 | `03-zero-skipping` | a measurement of sparsity, a clock count, a scanner for rows of flags | simulator |
| 4 | `04-two-images-in-the-convolution` | a schedule for two images in the convolution engine | LuaJIT |
| 5 | `05-a-faster-link` | the link's physical layer with SCK as a clock | simulator |
| 6 | `06-timing-autopsy` | a pipeline from a requantizer that is too slow, to 40 MHz | simulator, Radiant |
| 7 | `07-seed-statistics` | the statistics of seed sweeps, applied to this project's sweeps | LuaJIT |
| 8 | `08-popcount-order` | an order for the adder trees of the table network | LuaJIT |
| 9 | `09-bug-hunt` | corrections for the faults of a small engine | simulator |
| 10 | `10-an-engine-of-your-own` | a new instruction, from the interface definition to the engine | simulator |

"Simulator" is the Questa edition that Radiant installs. Its licence runs one simulation at a
time. Labs 7, 8 and 10 have a second part that no program checks, in which a design is built
with Radiant. The second part of lab 8 needs the Torch build of this repository, and that of
lab 10 the board.

Labs 1 and 2 go with the manual's first part, labs 3 and 4 with its chapters on the engines,
lab 5 with the link, labs 6 to 8 with the part on physical design, lab 9 with the part on
verification, and lab 10 with the whole book. `docs/syllabus.md` places them in a course.

## What to hand in

The files you completed, with the check passing, and a report that answers the questions at the
end of the handout. The check shows that the work does what was asked. The report shows that
you know why.

## For the instructor

Solutions, expected numbers, the scripts that wrote the data files, and notes are in
`instructor/`, with one folder per lab. That folder is not part of the students' copy.

```
luajit tools/lab.lua 6 --solution        checks the solution of lab 6
luajit tools/lab.lua all --solution      every solution must pass, and every lab as handed out must fail
luajit tools/lab.lua 3 --seal            writes the fingerprints of the answers of lab 3
```

The run over all labs takes about half an hour, most of it for the simulations of lab 5 and the
two builds of lab 6.
