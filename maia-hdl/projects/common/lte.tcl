# lte.tcl - LTE fronthaul uplink for plutoskyr2 (sourced after ofdm.tcl, which provides ofdm_mod_0 and ofdm_fft).
#
#   RX1 samples (util_ad9361_adc_fifo, divclk) --ul_in_fifo--> lte_ul_0 (sys_cpu_clk) + ul_fft (forward xfft 2048)
#     --ul_out_fifo (1024 x 64)--> lte_rx_mux_0 (divclk) --> axi_ad9361_adc_dma/fifo_wr
#   ofdm_mod_0 provides the timebase (RUN) and the register writes (ULCFG) from the TX command stream, and gets the ADC
#   sample count back for its underrun guard.
#
# DAC GPIO bit 10 (axi_ad9361 0xBC) = LTE mode: lte_ul runs and its records replace the cpack output at the ADC DMA.
# Bit 10 clear: lte_rx_mux passes cpack straight through, so every other RX path is unchanged.

create_bd_cell -type module -reference lte_ul lte_ul_0
create_bd_cell -type module -reference lte_rx_mux lte_rx_mux_0

set ul_fft [create_bd_cell -type ip -vlnv xilinx.com:ip:xfft:9.1 ul_fft]
set_property -dict [list CONFIG.transform_length {2048} CONFIG.implementation_options {pipelined_streaming_io} \
  CONFIG.run_time_configurable_transform_length {true} CONFIG.data_format {fixed_point} CONFIG.input_width {16} \
  CONFIG.phase_factor_width {16} CONFIG.scaling_options {unscaled} CONFIG.rounding_modes {truncation} \
  CONFIG.output_ordering {natural_order} CONFIG.cyclic_prefix_insertion {false} CONFIG.throttle_scheme {nonrealtime} \
  CONFIG.aresetn {true} CONFIG.target_clock_frequency {100}] $ul_fft

# LTE mode: DAC GPIO bit 10
ad_ip_instance xlslice lte_en_slice
ad_ip_parameter lte_en_slice CONFIG.DIN_WIDTH 32
ad_ip_parameter lte_en_slice CONFIG.DIN_FROM 10
ad_ip_parameter lte_en_slice CONFIG.DIN_TO 10
ad_connect axi_ad9361/up_dac_gpio_out lte_en_slice/Din
ad_connect lte_en_slice/Dout lte_ul_0/enable
ad_connect lte_en_slice/Dout lte_rx_mux_0/enable

# lte_ul + its FFT on sys_cpu_clk
ad_connect sys_cpu_clk         lte_ul_0/clk
ad_connect sys_cpu_resetn      lte_ul_0/resetn
ad_connect sys_cpu_clk         ul_fft/aclk
ad_connect lte_ul_0/fft_aresetn ul_fft/aresetn
ad_connect lte_ul_0/fft_cfg    ul_fft/S_AXIS_CONFIG
ad_connect lte_ul_0/fft_in     ul_fft/S_AXIS_DATA
ad_connect ul_fft/M_AXIS_DATA  lte_ul_0/fft_out

# timebase and register writes from the modulator, the ADC count and the DL counters back
ad_connect ofdm_mod_0/tb_start   lte_ul_0/tb_start
ad_connect ofdm_mod_0/tb_run     lte_ul_0/tb_run
ad_connect ofdm_mod_0/ulcfg_we   lte_ul_0/cfg_we
ad_connect ofdm_mod_0/ulcfg_addr lte_ul_0/cfg_addr
ad_connect ofdm_mod_0/ulcfg_data lte_ul_0/cfg_data
ad_connect lte_ul_0/rx_cnt       ofdm_mod_0/rx_cnt
ad_connect ofdm_mod_0/dl_late    lte_ul_0/dl_late
ad_connect ofdm_mod_0/dl_starve  lte_ul_0/dl_starve

# RX1 samples in: {Q, I} from the ADC FIFO (divclk) -> sys_cpu_clk
ad_ip_instance xlconcat ul_iq_concat
ad_ip_parameter ul_iq_concat CONFIG.NUM_PORTS 2
ad_connect util_ad9361_adc_fifo/dout_data_0 ul_iq_concat/In0
ad_connect util_ad9361_adc_fifo/dout_data_1 ul_iq_concat/In1
ad_ip_instance axis_data_fifo ul_in_fifo
ad_ip_parameter ul_in_fifo CONFIG.FIFO_DEPTH 16
ad_ip_parameter ul_in_fifo CONFIG.IS_ACLK_ASYNC 1
ad_ip_parameter ul_in_fifo CONFIG.TDATA_NUM_BYTES 4
ad_ip_parameter ul_in_fifo CONFIG.HAS_TLAST.VALUE_SRC USER
ad_ip_parameter ul_in_fifo CONFIG.HAS_TLAST 0
ad_ip_parameter ul_in_fifo CONFIG.SYNCHRONIZATION_STAGES 3
ad_connect util_ad9361_divclk/clk_out                 ul_in_fifo/s_axis_aclk
ad_connect util_ad9361_divclk_reset/peripheral_aresetn ul_in_fifo/s_axis_aresetn
ad_connect sys_cpu_clk                                ul_in_fifo/m_axis_aclk
ad_connect ul_iq_concat/dout                          ul_in_fifo/s_axis_tdata
ad_connect util_ad9361_adc_fifo/dout_valid_0          ul_in_fifo/s_axis_tvalid
ad_connect ul_in_fifo/M_AXIS                          lte_ul_0/s_axis

# records out: sys_cpu_clk -> divclk, with the write-side count for lte_ul's room check
ad_ip_instance axis_data_fifo ul_out_fifo
ad_ip_parameter ul_out_fifo CONFIG.FIFO_DEPTH 1024
ad_ip_parameter ul_out_fifo CONFIG.IS_ACLK_ASYNC 1
ad_ip_parameter ul_out_fifo CONFIG.TDATA_NUM_BYTES 8
ad_ip_parameter ul_out_fifo CONFIG.HAS_TLAST.VALUE_SRC USER
ad_ip_parameter ul_out_fifo CONFIG.HAS_TLAST 0
ad_ip_parameter ul_out_fifo CONFIG.HAS_WR_DATA_COUNT 1
ad_ip_parameter ul_out_fifo CONFIG.SYNCHRONIZATION_STAGES 3
ad_connect sys_cpu_clk                 ul_out_fifo/s_axis_aclk
ad_connect sys_cpu_resetn              ul_out_fifo/s_axis_aresetn
ad_connect util_ad9361_divclk/clk_out  ul_out_fifo/m_axis_aclk
ad_connect lte_ul_0/m_axis             ul_out_fifo/S_AXIS
ad_ip_instance xlslice ul_ofifo_cnt
ad_ip_parameter ul_ofifo_cnt CONFIG.DIN_WIDTH 32
ad_ip_parameter ul_ofifo_cnt CONFIG.DIN_FROM 10
ad_ip_parameter ul_ofifo_cnt CONFIG.DIN_TO 0
ad_connect ul_out_fifo/axis_wr_data_count ul_ofifo_cnt/Din
ad_connect ul_ofifo_cnt/Dout              lte_ul_0/ofifo_count

# the ADC DMA's FIFO port: cpack or the records
set net [get_bd_intf_nets -of_objects [get_bd_intf_pins axi_ad9361_adc_dma/fifo_wr]]
if {$net ne ""} { delete_bd_objs $net }
ad_connect util_ad9361_divclk/clk_out              lte_rx_mux_0/clk
ad_connect util_ad9361_adc_pack/packed_fifo_wr_en   lte_rx_mux_0/cp_en
ad_connect util_ad9361_adc_pack/packed_fifo_wr_data lte_rx_mux_0/cp_data
ad_connect lte_rx_mux_0/cp_ovf                      util_ad9361_adc_pack/packed_fifo_wr_overflow
ad_connect ul_out_fifo/M_AXIS                       lte_rx_mux_0/s_axis
ad_connect lte_rx_mux_0/dma_en                      axi_ad9361_adc_dma/fifo_wr_en
ad_connect lte_rx_mux_0/dma_data                    axi_ad9361_adc_dma/fifo_wr_din
ad_connect axi_ad9361_adc_dma/fifo_wr_overflow      lte_rx_mux_0/dma_ovf
puts "lte.tcl: lte_ul_0 [get_bd_intf_pins lte_ul_0/*]"
