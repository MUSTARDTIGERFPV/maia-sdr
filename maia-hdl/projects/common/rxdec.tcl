# rxdec.tcl - ADI's fixed x8 FIR decimator on RX1 (I and Q), as in ADI's Pluto firmware, plus x2 (rx_dec_gain.v). The alternative to
# maiafirtoiq.tcl (maia's DDC) for the IIO /8 path: ADC GPIO bit 0 (axi_ad9361 0xBC, `adi,axi-decimation-core-
# available`) selects decimated (1) or full-rate (0) samples. Source it instead of maia.tcl + maiafirtoiq.tcl, then
# cs12_cs8.tcl with the rx_* source variables set below.
#
#   util_ad9361_adc_fifo dout 0/1 --> rx_fir_decimator (divclk) --> util_ad9361_adc_pack fifo_wr_data 0/1
#   RX2 (dout 2/3) goes straight to the pack, with the decimator's valid, as maia's DDC path did.

ad_disconnect util_ad9361_adc_fifo/dout_data_0 util_ad9361_adc_pack/fifo_wr_data_0
ad_disconnect util_ad9361_adc_fifo/dout_data_1 util_ad9361_adc_pack/fifo_wr_data_1
ad_disconnect util_ad9361_adc_pack/fifo_wr_en util_ad9361_adc_fifo/dout_valid_0
ad_disconnect util_ad9361_adc_fifo/dout_enable_0 util_ad9361_adc_pack/enable_0
ad_disconnect util_ad9361_adc_fifo/dout_enable_1 util_ad9361_adc_pack/enable_1

ad_add_decimation_filter "rx_fir_decimator" 8 2 1 {61.44} {61.44} \
                         "$ad_hdl_dir/library/util_fir_int/coefile_int.coe"
ad_connect util_ad9361_divclk/clk_out rx_fir_decimator/aclk

# x2 with saturation after each FIR (ADI's coefficients give the decimator a gain of 0.5, -6.02 dB), before the
# bypass mux, so /8 and full rate read the same level
add_files -norecurse $::tezuka_hdl_dir/common/rx_dec_gain.v
for {set i 0} {$i < 2} {incr i} {
  delete_bd_objs [get_bd_nets -of_objects [get_bd_pins rx_fir_decimator/out_mux_$i/data_in_1]]
  create_bd_cell -type module -reference rx_dec_gain rx_fir_decimator/dec_gain_$i
  connect_bd_net [get_bd_pins rx_fir_decimator/fir_decimation_$i/m_axis_data_tdata]     [get_bd_pins rx_fir_decimator/dec_gain_$i/din]
  connect_bd_net [get_bd_pins rx_fir_decimator/dec_gain_$i/dout] [get_bd_pins rx_fir_decimator/out_mux_$i/data_in_1]
}

ad_ip_instance xlslice decim_slice
ad_ip_parameter decim_slice CONFIG.DIN_WIDTH 32
ad_ip_parameter decim_slice CONFIG.DIN_FROM 0
ad_ip_parameter decim_slice CONFIG.DIN_TO 0
ad_connect axi_ad9361/up_adc_gpio_out decim_slice/Din
ad_connect decim_slice/Dout rx_fir_decimator/active

ad_connect util_ad9361_adc_fifo/dout_valid_0  rx_fir_decimator/valid_in_0
ad_connect util_ad9361_adc_fifo/dout_enable_0 rx_fir_decimator/enable_in_0
ad_connect util_ad9361_adc_fifo/dout_data_0   rx_fir_decimator/data_in_0
ad_connect util_ad9361_adc_fifo/dout_valid_1  rx_fir_decimator/valid_in_1
ad_connect util_ad9361_adc_fifo/dout_enable_1 rx_fir_decimator/enable_in_1
ad_connect util_ad9361_adc_fifo/dout_data_1   rx_fir_decimator/data_in_1

ad_connect rx_fir_decimator/data_out_0   util_ad9361_adc_pack/fifo_wr_data_0
ad_connect rx_fir_decimator/data_out_1   util_ad9361_adc_pack/fifo_wr_data_1
ad_connect rx_fir_decimator/valid_out_0  util_ad9361_adc_pack/fifo_wr_en
ad_connect rx_fir_decimator/enable_out_0 util_ad9361_adc_pack/enable_0
ad_connect rx_fir_decimator/enable_out_1 util_ad9361_adc_pack/enable_1

# what cs12_cs8.tcl takes as the RX1 source (default: maia's mux_decim_i / mux_decim_q)
set rx_i_data   rx_fir_decimator/data_out_0
set rx_q_data   rx_fir_decimator/data_out_1
set rx_valid    rx_fir_decimator/valid_out_0
set rx_i_enable rx_fir_decimator/enable_out_0
set rx_q_enable rx_fir_decimator/enable_out_1
