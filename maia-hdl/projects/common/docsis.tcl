# docsis.tcl - PlutoSky CMTS for plutoskyr2: J.83B 256-QAM modulator + DOCSIS upstream capture
# (docs/fpga_interface.md). Sourced after dvb.tcl, and after ofdm.tcl / lte.tcl when the image has them.
#
#   TX:  ... -> [ofdm_mod_0 (bit 9) ->] j83b_mod_0 -> switchsrc/S00_AXIS -> ... -> upack -> DAC
#        (j83b_mod_0 is inserted on whatever drives switchsrc/S00_AXIS; pass-through when bit 11 is clear)
#   RX:  RX1 samples (util_ad9361_adc_fifo, divclk) --docsis_in_fifo--> us_capture_0 (sys_cpu_clk)
#          --docsis_out_fifo (1024 x 64)--> docsis_rx_mux_0 (divclk) --> axi_ad9361_adc_dma/fifo_wr
#        docsis_rx_mux_0 sits after lte_rx_mux_0 if there is one, else straight after cpack.
#   j83b_mod_0 owns the timebase (stepped by us_capture_0's ADC ticks) and forwards CFG / WIN to us_capture_0.
#   ID: axi_ad9361 up_adc_gpio_in (cf-ad9361-lpc register 0xB8) reads 0xD0C515vv, vv = interface version.
#
# DAC GPIO bit 11 (axi_ad9361 0xBC) = DOCSIS mode. Bits 8, 9 and 10 must be clear in DOCSIS mode.

create_bd_cell -type module -reference j83b_mod j83b_mod_0
create_bd_cell -type module -reference us_capture us_capture_0
create_bd_cell -type module -reference docsis_rx_mux docsis_rx_mux_0

ad_ip_instance xlslice docsis_en_slice
ad_ip_parameter docsis_en_slice CONFIG.DIN_WIDTH 32
ad_ip_parameter docsis_en_slice CONFIG.DIN_FROM 11
ad_ip_parameter docsis_en_slice CONFIG.DIN_TO 11
ad_connect axi_ad9361/up_dac_gpio_out docsis_en_slice/Din
ad_connect docsis_en_slice/Dout j83b_mod_0/enable
ad_connect docsis_en_slice/Dout us_capture_0/enable
ad_connect docsis_en_slice/Dout docsis_rx_mux_0/enable

ad_connect sys_cpu_clk    j83b_mod_0/clk
ad_connect sys_cpu_resetn j83b_mod_0/resetn
ad_connect sys_cpu_clk    us_capture_0/clk
ad_connect sys_cpu_resetn us_capture_0/resetn

# ---- TX: in front of switchsrc
set tx_net [get_bd_intf_nets -of_objects [get_bd_intf_pins switchsrc/S00_AXIS]]
set tx_src [get_bd_intf_pins -of_objects $tx_net -filter {MODE == Master}]
puts "docsis.tcl: j83b_mod_0 goes between $tx_src and switchsrc/S00_AXIS"
delete_bd_objs $tx_net
connect_bd_intf_net $tx_src [get_bd_intf_pins j83b_mod_0/s_axis]
connect_bd_intf_net [get_bd_intf_pins j83b_mod_0/m_axis] [get_bd_intf_pins switchsrc/S00_AXIS]

# ---- timebase, side bus, status
ad_connect us_capture_0/adc_tick  j83b_mod_0/adc_tick
ad_connect j83b_mod_0/tb_start    us_capture_0/tb_start
ad_connect j83b_mod_0/tb_run      us_capture_0/tb_run
ad_connect j83b_mod_0/ts_int      us_capture_0/ts_int
ad_connect j83b_mod_0/ts_frac     us_capture_0/ts_frac
ad_connect j83b_mod_0/cfg_we      us_capture_0/cfg_we
ad_connect j83b_mod_0/cfg_addr    us_capture_0/cfg_addr
ad_connect j83b_mod_0/cfg_data    us_capture_0/cfg_data
ad_connect j83b_mod_0/win_we      us_capture_0/win_we
ad_connect j83b_mod_0/win_id      us_capture_0/win_id
ad_connect j83b_mod_0/win_start   us_capture_0/win_start
ad_connect j83b_mod_0/win_len     us_capture_0/win_len
ad_connect j83b_mod_0/st_sent      us_capture_0/st_sent
ad_connect j83b_mod_0/st_underruns us_capture_0/st_underruns
ad_connect j83b_mod_0/st_fifo_fill us_capture_0/st_fifo_fill

# ---- RX1 samples in: {Q, I} (divclk) -> sys_cpu_clk
ad_ip_instance xlconcat docsis_iq_concat
ad_ip_parameter docsis_iq_concat CONFIG.NUM_PORTS 2
ad_connect util_ad9361_adc_fifo/dout_data_0 docsis_iq_concat/In0
ad_connect util_ad9361_adc_fifo/dout_data_1 docsis_iq_concat/In1
ad_ip_instance axis_data_fifo docsis_in_fifo
ad_ip_parameter docsis_in_fifo CONFIG.FIFO_DEPTH 16
ad_ip_parameter docsis_in_fifo CONFIG.IS_ACLK_ASYNC 1
ad_ip_parameter docsis_in_fifo CONFIG.TDATA_NUM_BYTES 4
ad_ip_parameter docsis_in_fifo CONFIG.HAS_TLAST.VALUE_SRC USER
ad_ip_parameter docsis_in_fifo CONFIG.HAS_TLAST 0
ad_ip_parameter docsis_in_fifo CONFIG.SYNCHRONIZATION_STAGES 3
ad_connect util_ad9361_divclk/clk_out                  docsis_in_fifo/s_axis_aclk
ad_connect util_ad9361_divclk_reset/peripheral_aresetn docsis_in_fifo/s_axis_aresetn
ad_connect sys_cpu_clk                                 docsis_in_fifo/m_axis_aclk
ad_connect docsis_iq_concat/dout                       docsis_in_fifo/s_axis_tdata
ad_connect util_ad9361_adc_fifo/dout_valid_0           docsis_in_fifo/s_axis_tvalid
ad_connect docsis_in_fifo/M_AXIS                       us_capture_0/s_axis

# ---- records out: sys_cpu_clk -> divclk
ad_ip_instance axis_data_fifo docsis_out_fifo
ad_ip_parameter docsis_out_fifo CONFIG.FIFO_DEPTH 1024
ad_ip_parameter docsis_out_fifo CONFIG.IS_ACLK_ASYNC 1
ad_ip_parameter docsis_out_fifo CONFIG.TDATA_NUM_BYTES 8
ad_ip_parameter docsis_out_fifo CONFIG.HAS_TLAST.VALUE_SRC USER
ad_ip_parameter docsis_out_fifo CONFIG.HAS_TLAST 0
ad_ip_parameter docsis_out_fifo CONFIG.HAS_WR_DATA_COUNT 1
ad_ip_parameter docsis_out_fifo CONFIG.SYNCHRONIZATION_STAGES 3
ad_connect sys_cpu_clk                docsis_out_fifo/s_axis_aclk
ad_connect sys_cpu_resetn             docsis_out_fifo/s_axis_aresetn
ad_connect util_ad9361_divclk/clk_out docsis_out_fifo/m_axis_aclk
ad_connect us_capture_0/m_axis        docsis_out_fifo/S_AXIS
ad_ip_instance xlslice docsis_ofifo_cnt
ad_ip_parameter docsis_ofifo_cnt CONFIG.DIN_WIDTH 32
ad_ip_parameter docsis_ofifo_cnt CONFIG.DIN_FROM 10
ad_ip_parameter docsis_ofifo_cnt CONFIG.DIN_TO 0
ad_connect docsis_out_fifo/axis_wr_data_count docsis_ofifo_cnt/Din
ad_connect docsis_ofifo_cnt/Dout              us_capture_0/ofifo_count

# ---- RX DMA FIFO port: after lte_rx_mux_0 if present, else after cpack
ad_connect util_ad9361_divclk/clk_out docsis_rx_mux_0/clk
if {[llength [get_bd_cells -quiet lte_rx_mux_0]]} {
  foreach p {dma_en dma_data dma_ovf} {
    set n [get_bd_nets -quiet -of_objects [get_bd_pins lte_rx_mux_0/$p]]
    if {$n ne ""} { delete_bd_objs $n }
  }
  ad_connect lte_rx_mux_0/dma_en    docsis_rx_mux_0/cp_en
  ad_connect lte_rx_mux_0/dma_data  docsis_rx_mux_0/cp_data
  ad_connect docsis_rx_mux_0/cp_ovf lte_rx_mux_0/dma_ovf
} else {
  set n [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins axi_ad9361_adc_dma/fifo_wr]]
  if {$n ne ""} { delete_bd_objs $n }
  ad_connect util_ad9361_adc_pack/packed_fifo_wr_en   docsis_rx_mux_0/cp_en
  ad_connect util_ad9361_adc_pack/packed_fifo_wr_data docsis_rx_mux_0/cp_data
  ad_connect docsis_rx_mux_0/cp_ovf                   util_ad9361_adc_pack/packed_fifo_wr_overflow
}
ad_connect docsis_out_fifo/M_AXIS              docsis_rx_mux_0/s_axis
ad_connect docsis_rx_mux_0/dma_en              axi_ad9361_adc_dma/fifo_wr_en
ad_connect docsis_rx_mux_0/dma_data            axi_ad9361_adc_dma/fifo_wr_din
ad_connect axi_ad9361_adc_dma/fifo_wr_overflow docsis_rx_mux_0/dma_ovf

# ---- bitstream ID in the ADC GPIO input register
set n [get_bd_nets -quiet -of_objects [get_bd_pins axi_ad9361/up_adc_gpio_in]]
if {$n eq ""} {
  ad_ip_instance xlconstant docsis_id
  ad_ip_parameter docsis_id CONFIG.CONST_WIDTH 32
  ad_ip_parameter docsis_id CONFIG.CONST_VAL 0xD0C51501
  ad_connect docsis_id/dout axi_ad9361/up_adc_gpio_in
} else {
  puts "docsis.tcl: WARNING axi_ad9361/up_adc_gpio_in is already driven ($n), no bitstream ID"
}
puts "docsis.tcl: j83b_mod_0 [get_bd_intf_pins j83b_mod_0/*] us_capture_0 [get_bd_intf_pins us_capture_0/*]"
