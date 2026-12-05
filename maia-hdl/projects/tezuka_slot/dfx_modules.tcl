# tezuka_slot, step 2: out-of-context synthesis of every slot module (top `slot_rm`, socket interface v1).
#   cd maia-hdl/projects/tezuka_slot && vivado -mode batch -source dfx_modules.tcl
# SLOT_MODULES (environment) limits the list, e.g. SLOT_MODULES="lte docsis".

set part xc7z020clg484-2
set P   [file normalize ..]
set out [file normalize slot_out]
source slot_ips.tcl

set files(blank)  [list $P/common/slot/modules/rm_blank.v]
set files(lte)    [list $P/common/slot/modules/rm_lte.v $P/common/slot/slot_id_rom.v \
                        $P/common/ofdm_mod.v $P/common/lte_ul.v $P/common/lte_cos_rom.v]
set files(docsis) [list $P/common/slot/modules/rm_docsis.v $P/common/slot/slot_id_rom.v \
                        $P/common/j83b_mod.v $P/common/j83b_rom.v $P/common/us_capture.v]

set mods {blank lte docsis}
if {[info exists ::env(SLOT_MODULES)]} { set mods $::env(SLOT_MODULES) }

foreach m $mods {
  set t0 [clock seconds]
  create_project -in_memory -part $part
  slot_create_ips $m $out/ip_$m
  if {[llength [get_ips -quiet]]} {
    generate_target all [get_ips]
    synth_ip [get_ips]
  }
  read_verilog $files($m)
  synth_design -mode out_of_context -top slot_rm -part $part -include_dirs [list $P/common/slot]
  write_checkpoint -force $out/rm_$m.dcp
  report_utilization -file $out/rm_${m}_synth_util.rpt
  close_project
  puts "SLOT-TIME module $m synthesized in [expr {[clock seconds] - $t0}] s"
}
