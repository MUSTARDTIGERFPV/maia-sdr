# tezuka_slot, step 1 (project mode, ADI scripts): build the plutoskyr2 block design and synthesize the static
# design with the slot as a black box, then save it with all implementation constraints for the DFX flow
# (dfx_impl.tcl). See run_slot.sh.
#   cd maia-hdl/projects/tezuka_slot && PROJECT_NAME=plutoskyr2 vivado -mode batch -source system_project.tcl

set IGNORE_VERSION_CHECK 1
source ../../adi-hdl/scripts/adi_env.tcl
source $ad_hdl_dir/projects/scripts/adi_project_xilinx.tcl
source $ad_hdl_dir/projects/scripts/adi_board.tcl
source ../tezuka_env.tcl

if {[info exists ::env(PROJECT_NAME)]} { set project_name $::env(PROJECT_NAME) } else { set project_name plutoskyr2 }
if {$project_name ne "plutoskyr2"} { error "tezuka_slot is for plutoskyr2 only" }
set p_device "xc7z020clg484-2"

adi_project $project_name
adi_project_files $project_name [list \
  "$::tezuka_hdl_dir/boards/$project_name/system_top_slot.v" \
  "$::tezuka_hdl_dir/boards/$project_name/system_constr.xdc" \
  "$ad_hdl_dir/library/common/ad_iobuf.v"]
set_property is_enabled false [get_files *system_sys_ps7_0.xdc]
set_property include_dirs [list "$::tezuka_hdl_dir/common/slot"] [current_fileset]

# shell build stamp (shell register 0x1C)
set slot_build [clock seconds]
set_property verilog_define [list "SLOT_BUILD=32'd$slot_build"] [current_fileset]
puts "SLOT: shell build stamp $slot_build"

if {$ADI_USE_OOC_SYNTHESIS == 1} {
  launch_runs -jobs $ADI_MAX_OOC_JOBS system_*_synth_1 synth_1
} else {
  launch_runs synth_1
}
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
  error "synth_1 failed"
}
open_run synth_1
file mkdir slot_out
write_checkpoint -force slot_out/static_synth.dcp
report_utilization -file slot_out/static_synth_util.rpt
set fh [open slot_out/build_stamp.txt w]; puts $fh $slot_build; close $fh
puts "SLOT: static_synth.dcp written"
