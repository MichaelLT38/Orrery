# One Radiant build: synthesis, map, place and route, bitstream. tools/build.lua sets these
# environment variables and starts it with radiantc.exe:
#
#   ORRERY_NAME  project/output name          (build\<name>\impl_1\<name>_impl_1.bin)
#   ORRERY_TOP   top module
#   ORRERY_SRCS  source files, space separated, relative to the repo root
#   ORRERY_PDC   constraint file, relative to the repo root
#   ORRERY_SYN   synplify (default) | lse
#   ORRERY_PASSES  (optional) number of place-and-route passes, best kept
#   ORRERY_DEV   (optional) device, default iCE40UP5K-SG48I
#   ORRERY_WARMBOOT  (optional) 1: the bitstream lets the WARMBOOT block start another image
set root [file normalize [file join [file dirname [info script]] ..]]
set name $::env(ORRERY_NAME)
set top  $::env(ORRERY_TOP)
set srcs $::env(ORRERY_SRCS)
set pdc  $::env(ORRERY_PDC)
set syn  [expr {[info exists ::env(ORRERY_SYN)] ? $::env(ORRERY_SYN) : "synplify"}]
set out  [file join $root build $name]

file delete -force $out
file mkdir $out
cd $out

set dev  [expr {[info exists ::env(ORRERY_DEV)] ? $::env(ORRERY_DEV) : "iCE40UP5K-SG48I"}]
prj_create -name $name -impl impl_1 -dev $dev -performance "High-Performance_1.2V" -synthesis $syn
foreach f $srcs { prj_add_source [file join $root $f] }
prj_add_source [file join $root $pdc]
prj_set_top_module $top
# ORRERY_PASSES = n: try n placements (different cost tables) and keep the best.
if {[info exists ::env(ORRERY_PASSES)]} {
  prj_set_strategy_value -strategy Strategy1 par_place_iterator=$::env(ORRERY_PASSES)
}
# "Enable Warm Boot" is off by default. Without it the chip ignores its WARMBOOT block, which a
# Fomu design uses to return to the Fomu's boot loader.
if {[info exists ::env(ORRERY_WARMBOOT)] && $::env(ORRERY_WARMBOOT) eq "1"} {
  prj_set_strategy_value -strategy Strategy1 bit_enable_warmboot=True
}
prj_save

prj_run_synthesis
prj_run_map
prj_run_par
prj_run_bitstream
prj_save
prj_close
