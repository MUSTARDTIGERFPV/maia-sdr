# slot_bd.tcl - tezuka_slot: take the slot's data paths out of the block design to system_top_slot.v, where the
# slot shell (common/slot/slot_shell.v) and the reconfigurable partition u_slot live. The partition is a plain
# top-level cell outside the block design, so the DFX flow can treat it as one.
#
#   TX:  axi_ad9361_dac_dma/m_axis (sys_cpu_clk) -> dma_domain_fifo -> slot_txdma_*   (out)
#        slot_upack_* (in, divclk) -> util_ad9361_dac_upack/s_axis
#   RX:  util_ad9361_adc_fifo dout 0..3 + valid -> slot_adc_* (out, divclk, before the decimator)
#        util_ad9361_adc_pack packed_fifo_wr -> slot_cp_* (out); slot_dma_* (in) -> axi_ad9361_adc_dma/fifo_wr
#   GPIO: up_dac_gpio_out, up_adc_gpio_out (out); slot_gpio_adc_in -> up_adc_gpio_in (ADC register 0xB8)
#   AXI-Lite: m_axi_slot 0x7C480000/128 KB (module window + shell registers), m_axi_slot_dvb 0x43C00000/256 KB
#   clocks: slot_clk = sys_cpu_clk (FCLK0), slot_samp_clk = util_ad9361_divclk, with their resets

add_files -norecurse $::tezuka_hdl_dir/common/slot/slot_shell.v
add_files -norecurse $::tezuka_hdl_dir/common/slot/slot_rm_stub.v
add_files -norecurse $::tezuka_hdl_dir/common/slot/slot_socket_ports.vh
set_property file_type {Verilog Header} [get_files slot_socket_ports.vh]

# ---- clocks and resets
create_bd_port -dir O -type clk slot_clk
set_property CONFIG.FREQ_HZ [get_property CONFIG.FREQ_HZ [get_bd_pins sys_ps7/FCLK_CLK0]] [get_bd_ports slot_clk]
ad_connect sys_cpu_clk slot_clk
create_bd_port -dir O slot_resetn
ad_connect sys_cpu_resetn slot_resetn
create_bd_port -dir O slot_samp_clk
ad_connect util_ad9361_divclk/clk_out slot_samp_clk
create_bd_port -dir O slot_samp_resetn
ad_connect util_ad9361_divclk_reset/peripheral_aresetn slot_samp_resetn

# ---- TX: the DMA on sys_cpu_clk (as dvb.tcl does), out of the block design
set clk_net [get_bd_nets -of_objects [get_bd_pins axi_ad9361_dac_dma/m_axis_aclk]]
if {$clk_net ne ""} { disconnect_bd_net $clk_net [get_bd_pins axi_ad9361_dac_dma/m_axis_aclk] }
ad_connect sys_cpu_clk axi_ad9361_dac_dma/m_axis_aclk
set net [get_bd_intf_nets -of_objects [get_bd_intf_pins axi_ad9361_dac_dma/m_axis]]
if {$net ne ""} { delete_bd_objs $net }

# the DMA IP keeps the CLK_DOMAIN of its original clock on m_axis: a same-clock FIFO launders it (see dvb.tcl)
ad_ip_instance axis_data_fifo dma_domain_fifo
ad_ip_parameter dma_domain_fifo CONFIG.FIFO_DEPTH 16
ad_ip_parameter dma_domain_fifo CONFIG.IS_ACLK_ASYNC 0
ad_ip_parameter dma_domain_fifo CONFIG.HAS_TLAST.VALUE_SRC USER
ad_ip_parameter dma_domain_fifo CONFIG.HAS_TLAST 0
ad_connect sys_cpu_clk    dma_domain_fifo/s_axis_aclk
ad_connect sys_cpu_resetn dma_domain_fifo/s_axis_aresetn
ad_connect axi_ad9361_dac_dma/m_axis dma_domain_fifo/S_AXIS

create_bd_port -dir O -from 63 -to 0 slot_txdma_tdata
create_bd_port -dir O slot_txdma_tvalid
create_bd_port -dir I slot_txdma_tready
ad_connect dma_domain_fifo/m_axis_tdata  slot_txdma_tdata
ad_connect dma_domain_fifo/m_axis_tvalid slot_txdma_tvalid
ad_connect dma_domain_fifo/m_axis_tready slot_txdma_tready

create_bd_port -dir I -from 63 -to 0 slot_upack_data
create_bd_port -dir I slot_upack_valid
create_bd_port -dir O slot_upack_ready
create_bd_port -dir O slot_upack_rd_en
ad_connect slot_upack_data  util_ad9361_dac_upack/s_axis_data
ad_connect slot_upack_valid util_ad9361_dac_upack/s_axis_valid
ad_connect slot_upack_ready util_ad9361_dac_upack/s_axis_ready
# fifo_rd_en is an input of the pack (driven by the TX x8 interpolator): tap its net
connect_bd_net -net [get_bd_nets -of_objects [get_bd_pins util_ad9361_dac_upack/fifo_rd_en]]   [get_bd_ports slot_upack_rd_en]

# ---- RX: raw ADC samples out, cpack output out, the DMA's write port in
ad_ip_instance xlconcat slot_adc_concat
ad_ip_parameter slot_adc_concat CONFIG.NUM_PORTS 4
for {set i 0} {$i < 4} {incr i} {
  ad_connect util_ad9361_adc_fifo/dout_data_$i slot_adc_concat/In$i
}
create_bd_port -dir O -from 63 -to 0 slot_adc_data
create_bd_port -dir O slot_adc_valid
ad_connect slot_adc_concat/dout slot_adc_data
ad_connect util_ad9361_adc_fifo/dout_valid_0 slot_adc_valid

set net [get_bd_intf_nets -of_objects [get_bd_intf_pins axi_ad9361_adc_dma/fifo_wr]]
if {$net ne ""} { delete_bd_objs $net }
create_bd_port -dir O slot_cp_en
create_bd_port -dir O -from 63 -to 0 slot_cp_data
create_bd_port -dir I slot_cp_ovf
create_bd_port -dir I slot_dma_en
create_bd_port -dir I -from 63 -to 0 slot_dma_data
create_bd_port -dir O slot_dma_ovf
ad_connect util_ad9361_adc_pack/packed_fifo_wr_en       slot_cp_en
ad_connect util_ad9361_adc_pack/packed_fifo_wr_data     slot_cp_data
ad_connect slot_cp_ovf    util_ad9361_adc_pack/packed_fifo_wr_overflow
ad_connect slot_dma_en    axi_ad9361_adc_dma/fifo_wr_en
ad_connect slot_dma_data  axi_ad9361_adc_dma/fifo_wr_din
ad_connect axi_ad9361_adc_dma/fifo_wr_overflow slot_dma_ovf

# ---- GPIO copies and the ID input
create_bd_port -dir O -from 31 -to 0 slot_gpio_dac
create_bd_port -dir O -from 31 -to 0 slot_gpio_adc
create_bd_port -dir I -from 31 -to 0 slot_gpio_adc_in
ad_connect axi_ad9361/up_dac_gpio_out slot_gpio_dac
ad_connect axi_ad9361/up_adc_gpio_out slot_gpio_adc
ad_connect slot_gpio_adc_in axi_ad9361/up_adc_gpio_in

# ---- AXI-Lite windows on GP0
proc slot_axil_port {name offset range} {
  create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 $name
  set_property -dict [list CONFIG.PROTOCOL AXI4LITE CONFIG.ADDR_WIDTH 32 CONFIG.DATA_WIDTH 32 \
    CONFIG.FREQ_HZ [get_property CONFIG.FREQ_HZ [get_bd_pins sys_ps7/FCLK_CLK0]]] [get_bd_intf_ports $name]
  set ic axi_gp0_interconnect
  set n [get_property CONFIG.NUM_MI [get_bd_cells $ic]]
  set_property CONFIG.NUM_MI [expr {$n + 1}] [get_bd_cells $ic]
  set m [format M%02d $n]
  connect_bd_intf_net [get_bd_intf_pins $ic/${m}_AXI] [get_bd_intf_ports $name]
  if {[get_bd_pins -quiet $ic/${m}_ACLK] ne ""} {
    connect_bd_net [get_bd_pins sys_ps7/FCLK_CLK0] [get_bd_pins $ic/${m}_ACLK]
    connect_bd_net [get_bd_pins sys_rstgen/peripheral_aresetn] [get_bd_pins $ic/${m}_ARESETN]
  }
  assign_bd_address -offset $offset -range $range \
    -target_address_space [get_bd_addr_spaces sys_ps7/Data] [get_bd_addr_segs $name/Reg] -force
}
slot_axil_port m_axi_slot     0x7C480000 0x00020000
slot_axil_port m_axi_slot_dvb 0x43C00000 0x00040000
set_property CONFIG.ASSOCIATED_BUSIF {m_axi_slot:m_axi_slot_dvb} [get_bd_ports slot_clk]
