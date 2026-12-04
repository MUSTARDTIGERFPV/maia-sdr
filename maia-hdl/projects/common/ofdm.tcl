# Generic OFDM modulator (ofdm_mod.v + xfft) between the DAC DMA domain FIFO and the DVB-S2 source switch.
# up_dac_gpio_out bit 9 = 1: the DMA stream is the command stream of rust/hdz-tx/src/fabric.rs and the module emits
# IQ; bit 9 = 0: pass-through (every other TX path unchanged). Needs dvb.tcl (dma_domain_fifo, switchsrc) first.
set net [get_bd_intf_nets -of_objects [get_bd_intf_pins dma_domain_fifo/M_AXIS]]
if {$net ne ""} { delete_bd_objs $net }

create_bd_cell -type module -reference ofdm_mod ofdm_mod_0

set ofdm_fft [create_bd_cell -type ip -vlnv xilinx.com:ip:xfft:9.1 ofdm_fft]
set_property -dict [list CONFIG.transform_length {4096} CONFIG.implementation_options {pipelined_streaming_io} \
  CONFIG.run_time_configurable_transform_length {true} CONFIG.data_format {fixed_point} CONFIG.input_width {16} \
  CONFIG.phase_factor_width {16} CONFIG.scaling_options {unscaled} CONFIG.rounding_modes {truncation} \
  CONFIG.output_ordering {natural_order} CONFIG.cyclic_prefix_insertion {true} CONFIG.throttle_scheme {nonrealtime} \
  CONFIG.aresetn {true} CONFIG.target_clock_frequency {100}] $ofdm_fft

ad_ip_instance xlslice ofdm_en_slice
ad_ip_parameter ofdm_en_slice CONFIG.DIN_WIDTH 32
ad_ip_parameter ofdm_en_slice CONFIG.DIN_FROM 9
ad_ip_parameter ofdm_en_slice CONFIG.DIN_TO 9
ad_connect axi_ad9361/up_dac_gpio_out ofdm_en_slice/Din
ad_connect ofdm_en_slice/Dout ofdm_mod_0/enable

ad_connect sys_cpu_clk    ofdm_mod_0/clk
ad_connect sys_cpu_resetn ofdm_mod_0/resetn
ad_connect sys_cpu_clk    ofdm_fft/aclk
ad_connect ofdm_mod_0/fft_aresetn ofdm_fft/aresetn

puts "ofdm_mod_0 interfaces: [get_bd_intf_pins ofdm_mod_0/*]"
ad_connect dma_domain_fifo/M_AXIS ofdm_mod_0/s_axis
ad_connect ofdm_mod_0/m_axis      switchsrc/S00_AXIS
ad_connect ofdm_mod_0/fft_cfg     ofdm_fft/S_AXIS_CONFIG
ad_connect ofdm_mod_0/fft_in      ofdm_fft/S_AXIS_DATA
ad_connect ofdm_fft/M_AXIS_DATA   ofdm_mod_0/fft_out
