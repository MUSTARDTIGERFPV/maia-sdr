# build_module.tcl, called by build_module.sh: synthesize a module out of context, place and route it inside the
# locked shell, check it, write the partial bitstream.
lassign $argv slot shell out mod vid
set part xc7z020clg484-2
proc stamp {msg} { puts "SLOT-TIME [clock format [clock seconds] -format %H:%M:%S] $msg" }

stamp "synthesis"
create_project -in_memory -part $part
# optional ips.tcl in the module directory: create_ip / set_property calls; $ipdir is where the cores go
if {[file exists $mod/ips.tcl]} {
  set ipdir $out/ip
  file delete -force $ipdir
  file mkdir $ipdir
  source $mod/ips.tcl
  generate_target all [get_ips]
  synth_ip [get_ips]
}
set fh [open $out/rtl.txt]; set rtl [split [string trim [read $fh]] "\n"]; close $fh
foreach f $rtl { if {[file extension $f] eq ".sv"} { read_verilog -sv $f } else { read_verilog $f } }
foreach f [glob -nocomplain $mod/*.mem $mod/*.hex] { add_files $f }
synth_design -mode out_of_context -top slot_rm -part $part -include_dirs [list $slot $mod] \
  -verilog_define SLOT_MODULE_ID=$vid
write_checkpoint -force $out/rm.dcp
report_utilization -file $out/synth_util.rpt
# the shell owns the clocks: global buffers and clock generators cannot be in the slot
set bad [get_cells -quiet -hierarchical -filter {REF_NAME =~ BUFG* || REF_NAME =~ MMCM* || REF_NAME =~ PLL*}]
if {[llength $bad]} { error "SLOT-RESULT not allowed in a slot module: $bad" }
close_project

stamp "place and route in the locked shell"
open_checkpoint $shell/static_routed.dcp
read_checkpoint -cell u_slot $out/rm.dcp
opt_design -directive Explore
place_design -directive Explore
phys_opt_design -directive Explore
route_design -directive Explore
proc wns {} { get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup] }
proc whs {} { get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold] }
if {[wns] < 0} {
  phys_opt_design -directive AggressiveExplore
  route_design -directive Explore
}
set res [format "timing: WNS=%.3f WHS=%.3f" [wns] [whs]]
puts "SLOT-RESULT $res"
set fh [open $out/results.txt w]; puts $fh $res; close $fh
write_checkpoint -force $out/top_routed.dcp
report_timing_summary -max_paths 20 -file $out/timing.rpt
report_utilization -cells [get_cells u_slot] -file $out/util.rpt
report_utilization -pblocks [get_pblocks pblock_slot] -file $out/pblock_util.rpt
if {[wns] < 0 || [whs] < 0} { error "SLOT-RESULT timing not met, see timing.rpt" }
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force $out/top
close_project

stamp "pr_verify"
pr_verify -full_check -initial $shell/top_blank_routed.dcp -additional $out/top_routed.dcp -file $out/pr_verify.rpt
stamp "done"
