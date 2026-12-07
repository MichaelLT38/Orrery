# Power estimate of the routed designs, with Radiant's power calculator.
#
#   radiantc tools\power.tcl
#   set ORRERY_POWER_DESIGNS=npu npu_bnn npu_cnn lutnet_hw     (default: all four)
#
# For each design it loads build/<design>/impl_1/<design>_impl_1.udb in calculation mode (the
# placed and routed netlist) and sets the clock to 24 MHz. The activity factor, which is how
# often a flip-flop output changes as a percentage of the clock, is measured by
# tools/activity.lua in build/post_<design>/<design>.vcd, the dump that tools/sim_post.lua
# writes while one program runs on the routed netlist. Without that file the calculator's
# default of 10 % is used, and the output says so. (luajit must be on the PATH.)
#
# Output: docs/measurements/power.lua, a Lua table read by tools/results.lua, and the
# calculator's full text report per design in build/power/.
# Conditions: typical process, 25 C ambient, the supplies of the board (1.2 V core, 3.3 V I/O).
# This is an estimate from the vendor's power model, which the tool itself marks as preliminary
# for this device. It has not been compared with a measurement on the board.
set root [file normalize [file join [file dirname [info script]] ..]]
set designs [expr {[info exists ::env(ORRERY_POWER_DESIGNS)] ? $::env(ORRERY_POWER_DESIGNS) : "npu npu_bnn npu_cnn lutnet_hw"}]
set outdir [file join $root build power]
file mkdir $outdir

# one "<label> : <static> W, <dynamic> W, <total> W" line of the report, in milliwatts
proc mw {text label} {
  if {[regexp -line "^[string map {. \\. ( \\( ) \\)} $label]\\s*:\\s*(\[0-9.\]+) W, (\[0-9.\]+) W, (\[0-9.\]+) W" $text -> s d t]} {
    return [list [expr {$s * 1000.0}] [expr {$d * 1000.0}]]
  }
  return {0 0}
}
# "<block> Total Dynamic Power (W) : x" in milliwatts
proc block_mw {text block kind} {
  if {[regexp -line "^$block Total $kind Power \\(W\\)\\s*:\\s*(\[0-9.\]+)" $text -> v]} { return [expr {$v * 1000.0}] }
  return 0
}

set lua "-- Power estimates, written by tools/power.tcl from the routed designs. Do not edit by hand.\n"
append lua "-- Milliwatts. static + dynamic = total. Typical process, 25 C, 24 MHz.\nreturn \{\n"
set all_vcd 1
foreach name $designs {
  set udb [file join $root build $name impl_1 ${name}_impl_1.udb]
  if {![file exists $udb]} { puts "power: $name has no routed design ($udb)"; continue }
  set vcd [file join $root build post_$name $name.vcd]
  set pcf [file join $outdir $name.pcf]
  set rpt [file join $outdir $name.txt]
  file delete -force $pcf $rpt
  pwc_new_project $pcf -udb $udb
  pwc_set_freq 24
  set source "default activity factor of 10 %"
  set af 10.0
  set clocks 0
  set vo [file join $root build post_$name $name.vo]
  if {[file exists $vcd] && [file exists $vo]} {
    if {[catch {exec luajit [file join $root tools activity.lua] $vo $vcd} line] || ![regexp {^af ([0-9.]+) registers (\d+) clocks (\d+)} $line -> a regs clocks]} {
      puts "power: $name: no activity factor from the dump ($line)"
    } else {
      set af $a
      set source "activity factor $af %, measured over $clocks clocks of one program run in the post-route simulation"
      pwc_set_af $af
    }
  }
  if {![string match "activity factor*" $source]} { set all_vcd 0 }
  pwc_calculate
  pwc_gen_report $rpt
  pwc_save_project $pcf
  pwc_close_project
  set f [open $rpt]; set text [read $f]; close $f
  lassign [mw $text "Total Power Est. Design"] s d
  append lua [format "  %s = \{ static_mw = %.3f, dynamic_mw = %.3f, af_percent = %.3f, af_clocks = %d, activity = %s,\n" $name $s $d $af $clocks "\"$source\""]
  append lua [format "    dynamic = \{ logic = %.3f, clocks = %.3f, io = %.3f, block_ram = %.3f, dsp = %.3f, spram = %.3f \} \},\n" \
    [block_mw $text "Logic Block" Dynamic] [block_mw $text "Clocks" Dynamic] [block_mw $text "I/O" Dynamic] \
    [block_mw $text "Block RAM" Dynamic] [block_mw $text "DSP" Dynamic] [block_mw $text "SRAM" Dynamic]]
  puts [format "power: %-10s static %.2f mW, dynamic %.2f mW (%s)" $name $s $d $source]
}
append lua "  note = \"Estimate by Radiant's power calculator from the routed netlist: typical process, 25 C, clock 24 MHz. "
if {$all_vcd} {
  append lua "The activity factor is how often a flip-flop output changes, as a percentage of the clock. It is measured in the post-route simulation of each design during one program run with random input data (tools/activity.lua), and applied to the whole design. The measured window is the program's run time rounded up to whole SPI bytes of 64 clocks, because the PC keeps its clock running while the chip computes. The programs in those simulations are small networks of the same kind as the MNIST models (tb/post), so the activity is that of the engines at work on random data. "
} else {
  append lua "Where no simulation activity was available, the calculator's default activity factor of 10 % was used. "
}
append lua "Energy per image is total power times the computing time; the time the link needs to deliver an image is not included. Not compared with a measurement.\",\n\}\n"
set f [open [file join $root docs measurements power.lua] w]; puts -nonewline $f $lua; close $f
puts "power: written docs/measurements/power.lua"
