# tezuka_slot, step 3 (non-project DFX): static + lte, lock the static at routing level, then docsis and blank
# against it, pr_verify, bitstreams. Needs slot_out/static_synth.dcp (system_project.tcl) and slot_out/rm_*.dcp
# (dfx_modules.tcl).
#   cd maia-hdl/projects/tezuka_slot && SLOT_PBLOCK=rpb vivado -mode batch -source dfx_impl.tcl
# SLOT_PBLOCK: rpb (DESIGN.md RP-B, L-shaped, 60% of the device) or rpa (RP-A, 44%).

set pb  $::env(SLOT_PBLOCK)
set out [file normalize slot_out/$pb]
set rm  [file normalize slot_out]
file mkdir $out

set ranges(rpa) {SLICE_X50Y0:SLICE_X113Y99 RAMB18_X3Y0:RAMB18_X5Y39 RAMB36_X3Y0:RAMB36_X5Y19 DSP48_X3Y0:DSP48_X4Y39}
set ranges(rpb) {SLICE_X50Y0:SLICE_X113Y99 SLICE_X50Y100:SLICE_X105Y149
                 RAMB18_X3Y0:RAMB18_X5Y39 RAMB18_X3Y40:RAMB18_X4Y59
                 RAMB36_X3Y0:RAMB36_X5Y19 RAMB36_X3Y20:RAMB36_X4Y29
                 DSP48_X3Y0:DSP48_X4Y59}

# the first module is implemented with the static and fixes it; the others are placed and routed against it
set first lte
set others {docsis blank}

proc stamp {msg} { puts "SLOT-TIME [clock format [clock seconds] -format %H:%M:%S] $msg" }
set results $out/results.txt
file delete -force $results
proc result {tag} {
  global results
  set tp [get_timing_paths -max_paths 1 -nworst 1 -setup]
  set th [get_timing_paths -max_paths 1 -nworst 1 -hold]
  set s [format "%s WNS=%.3f WHS=%.3f" $tag [get_property SLACK $tp] [get_property SLACK $th]]
  puts "SLOT-RESULT $s"
  set fh [open $results a]; puts $fh $s; close $fh
}
proc reports {name} {
  global out
  report_timing_summary -max_paths 20 -file $out/top_${name}_timing.rpt
  report_utilization -file $out/top_${name}_util.rpt
  report_utilization -cells [get_cells u_slot] -file $out/rm_${name}_util.rpt
  report_utilization -hierarchical -hierarchical_depth 2 -file $out/top_${name}_util_hier.rpt
}
proc bitstreams {name} {
  global out
  set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
  write_bitstream -force $out/top_$name
}

# ---- static + first module
stamp "static+$first start"
open_checkpoint $rm/static_synth.dcp
set_property HD.RECONFIGURABLE true [get_cells u_slot]
read_checkpoint -cell u_slot $rm/rm_$first.dcp

create_pblock pblock_slot
add_cells_to_pblock pblock_slot [get_cells u_slot]
resize_pblock pblock_slot -add $ranges($pb)
set_property SNAPPING_MODE ON [get_pblocks pblock_slot]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_slot]
set fh [open $out/pblock.xdc w]
puts $fh "create_pblock pblock_slot"
puts $fh "add_cells_to_pblock \[get_pblocks pblock_slot\] \[get_cells u_slot\]"
puts $fh "resize_pblock \[get_pblocks pblock_slot\] -add {$ranges($pb)}"
puts $fh "set_property SNAPPING_MODE ON \[get_pblocks pblock_slot\]"
puts $fh "set_property RESET_AFTER_RECONFIG true \[get_pblocks pblock_slot\]"
close $fh

report_drc -ruledecks {dfx_checks} -file $out/drc_dfx_pre.rpt -quiet
opt_design -directive Explore
place_design -directive Explore
phys_opt_design -directive Explore
route_design -directive Explore
if {[get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]] < 0} {
  phys_opt_design -directive AggressiveExplore
  route_design -directive Explore
}
stamp "static+$first routed"
write_checkpoint -force $out/top_${first}_routed.dcp
reports $first
report_utilization -pblocks [get_pblocks pblock_slot] -file $out/pblock_util.rpt
result $first
bitstreams $first
stamp "static+$first bitstreams"

update_design -cell u_slot -black_box
lock_design -level routing
write_checkpoint -force $out/static_routed.dcp
report_utilization -file $out/static_util.rpt
close_project

# ---- the other modules against the locked static
foreach m $others {
  stamp "$m start"
  open_checkpoint $out/static_routed.dcp
  read_checkpoint -cell u_slot $rm/rm_$m.dcp
  opt_design -directive Explore
  place_design -directive Explore
  phys_opt_design -directive Explore
  route_design -directive Explore
  if {[get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]] < 0} {
    phys_opt_design -directive AggressiveExplore
    route_design -directive Explore
  }
  stamp "$m routed"
  write_checkpoint -force $out/top_${m}_routed.dcp
  reports $m
  result $m
  bitstreams $m
  stamp "$m bitstreams"
  close_project
}

stamp "pr_verify start"
set add {}
foreach m $others { lappend add $out/top_${m}_routed.dcp }
pr_verify -full_check -initial $out/top_${first}_routed.dcp -additional $add -file $out/pr_verify.rpt
stamp "pr_verify done"
