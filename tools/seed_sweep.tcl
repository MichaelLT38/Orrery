# Placement-seed sweep: place and route a built design once per seed and time each result.
#
# Fmax depends on the placement seed ("cost table"), so one build gives one sample. This script
# collects more samples without rebuilding: it reuses the mapped design in build/<design>/impl_1
# and writes its results to <out>/<design>/, leaving the published build untouched.
#
#   set ORRERY_SWEEP_DESIGNS=npu npu_bnn npu_cnn lutnet_hw      (default: all four)
#   set ORRERY_SWEEP_SEEDS=1 2 3 4 5 6 7 8                      (default: 1..8)
#   set ORRERY_SWEEP_OUT=build/seeds                            (default; relative to the repository)
#   radiantc tools\seed_sweep.tcl
#
# Per seed it writes seed_<k>.par (routing result) and seed_<k>.twr (timing report). A seed whose
# .twr already exists is skipped, so an interrupted sweep can be restarted.
# Summarise with:  luajit tools/report.lua --seeds build/seeds
# tools/seeds.lua starts this script once per seed, several at a time, and prints the summary.
set root [file normalize [file join [file dirname [info script]] ..]]
set designs [expr {[info exists ::env(ORRERY_SWEEP_DESIGNS)] ? $::env(ORRERY_SWEEP_DESIGNS) : "npu npu_bnn npu_cnn lutnet_hw"}]
set seeds   [expr {[info exists ::env(ORRERY_SWEEP_SEEDS)]   ? $::env(ORRERY_SWEEP_SEEDS)   : "1 2 3 4 5 6 7 8"}]
set outdir  [expr {[info exists ::env(ORRERY_SWEEP_OUT)]     ? $::env(ORRERY_SWEEP_OUT)     : "build/seeds"}]

foreach name $designs {
  set map [file join $root build $name impl_1 ${name}_impl_1_map.udb]
  if {![file exists $map]} { puts "seed_sweep: $name has no mapped design ($map); build it first"; continue }
  set out [file join $root $outdir $name]
  file mkdir $out
  cd $out
  foreach k $seeds {
    set twr [file join $out seed_$k.twr]
    if {[file exists $twr]} { puts "seed_sweep: $name seed $k already done"; continue }
    set t0 [clock seconds]
    # the same options the project flow uses (build/<design>/impl_1/<design>_impl_1.p2t), with the seed in -t
    catch {exec par -w -t $k -cores 1 -hsp m -exp parPathBased=ON $map [file join $out seed_$k.udb] >& [file join $out seed_$k.parlog]}
    if {[file exists [file join $out seed_$k.udb]]} {
      catch {exec timing -sethld -v 10 -u 10 -endpoints 10 -nperend 1 -sp High-Performance_1.2V -hsp m \
               -rpt $twr [file join $out seed_$k.udb] >& [file join $out seed_$k.timlog]}
    }
    file delete -force [file join $out seed_$k.udb] [file join $out seed_$k.parlog] [file join $out seed_$k.timlog]
    puts "seed_sweep: $name seed $k finished in [expr {[clock seconds] - $t0}] s"
  }
}
