# Synthesis and map only, for experiments: no place and route, no bitstream.
# The mapped design is what tools/seed_sweep.tcl places and routes with several seeds.
# Started by tools/build.lua ... --map-only, with the same environment variables as scripts/build.tcl:
#   ORRERY_NAME  project/output name          (build\<name>\impl_1\<name>_impl_1_map.udb)
#   ORRERY_TOP   top module
#   ORRERY_SRCS  source files, space separated, relative to the repo root
#   ORRERY_PDC   constraint file, relative to the repo root
# (This is a separate file because scripts/build.tcl is part of the fingerprint of the published
# bitstreams: a change to it marks all four as out of date.)
set root [file normalize [file join [file dirname [info script]] ..]]
set name $::env(ORRERY_NAME)
set out  [file join $root build $name]

file delete -force $out
file mkdir $out
cd $out

prj_create -name $name -impl impl_1 -dev iCE40UP5K-SG48I -performance "High-Performance_1.2V" -synthesis synplify
foreach f $::env(ORRERY_SRCS) { prj_add_source [file join $root $f] }
prj_add_source [file join $root $::env(ORRERY_PDC)]
prj_set_top_module $::env(ORRERY_TOP)
prj_save

prj_run_synthesis
prj_run_map
prj_save
prj_close
