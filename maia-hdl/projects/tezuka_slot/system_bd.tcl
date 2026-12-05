# tezuka_slot: plutoskyr2 with one reconfigurable module slot (DFX). Stock tezuka without maia, the DVB-S2 chain and
# the sweeper; ADI's x8 decimator instead of maia's DDC on the IIO /8 path; the slot shell in system_top_slot.v.
# Same addresses and interrupts as stock for everything that stays, so the stock device tree and drivers bind.
#   0x79020000 axi_ad9361 ADC, 0x79024000 DAC   0x7C400000 RX DMA (ps-13), 0x7C420000 TX DMA (ps-12)
#   0x7C480000 module window, 0x7C490000 shell registers, 0x43C00000 module window (DVB addresses)

if {$project_name ne "plutoskyr2"} {
  puts "CRITICAL WARNING: tezuka_slot is for plutoskyr2 only, not '$project_name'."
  exit 1
}
set lvds "lvds"
set dac_dds "dac_dds"
set txfir "txfir"
set txcs8 "txcs8"

source $::tezuka_hdl_dir/common/xilinx_init.tcl
add_files -norecurse $::tezuka_hdl_dir/common/tx_cs8_unpack.v
source $::tezuka_hdl_dir/boards/$project_name/ps7.tcl
# HP1 is maia's spectrometer port; nothing uses it in this shell
ad_ip_parameter sys_ps7 CONFIG.PCW_USE_S_AXI_HP1 0
source $::tezuka_hdl_dir/common/xilinx_ad9361.tcl
source $::tezuka_hdl_dir/boards/$project_name/ports.tcl

# the two DMAs on HP2 (maia.tcl does this in the stock design)
ad_mem_hp2_interconnect sys_cpu_clk sys_ps7/S_AXI_HP2
ad_mem_hp2_interconnect sys_cpu_clk axi_ad9361_adc_dma/m_dest_axi
ad_mem_hp2_interconnect sys_cpu_clk axi_ad9361_dac_dma/m_src_axi

source $::tezuka_hdl_dir/common/rxdec.tcl
source $::tezuka_hdl_dir/common/cs12_cs8.tcl
source $::tezuka_hdl_dir/common/txfir.tcl
source $::tezuka_hdl_dir/common/tx_cs8.tcl
source $::tezuka_hdl_dir/tezuka_slot/slot_bd.tcl
