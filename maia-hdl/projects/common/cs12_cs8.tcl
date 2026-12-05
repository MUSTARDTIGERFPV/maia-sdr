# Instantiates and connects dual-channel cs12_8mux blocks for 8-bit/12-bit packed streaming.
# Slices ADC GPIO bit 0 to synchronously drive zero_count and prevent cross-channel buffer drift.

# The RX1 source is maia's DDC mux (maiafirtoiq.tcl) unless rx_i_data etc. are set (rxdec.tcl sets them).
if {![info exists rx_i_data]}   { set rx_i_data   mux_decim_i/data_out }
if {![info exists rx_q_data]}   { set rx_q_data   mux_decim_q/data_out }
if {![info exists rx_valid]}    { set rx_valid    mux_decim_i/valid_out }
if {![info exists rx_i_enable]} { set rx_i_enable mux_decim_i/enable_out }
if {![info exists rx_q_enable]} { set rx_q_enable mux_decim_q/enable_out }

# First delete existing connections. The RX1 source's nets are removed from the pack's side: ad_disconnect also
# deletes the pin named first, which would take a hierarchical pin (rxdec.tcl's decimator) with it.

ad_disconnect util_ad9361_adc_pack/fifo_wr_data_0 $rx_i_data
ad_disconnect util_ad9361_adc_pack/fifo_wr_data_1 $rx_q_data
ad_disconnect util_ad9361_adc_fifo/dout_data_2 util_ad9361_adc_pack/fifo_wr_data_2
ad_disconnect util_ad9361_adc_fifo/dout_data_3 util_ad9361_adc_pack/fifo_wr_data_3

ad_disconnect util_ad9361_adc_pack/fifo_wr_en $rx_valid

ad_disconnect util_ad9361_adc_pack/enable_0 $rx_i_enable
ad_disconnect util_ad9361_adc_pack/enable_1 $rx_q_enable

ad_disconnect util_ad9361_adc_fifo/dout_enable_2 util_ad9361_adc_pack/enable_2
ad_disconnect util_ad9361_adc_fifo/dout_enable_3 util_ad9361_adc_pack/enable_3

# Generate synchronous reset for zero_count from ADC GPIO 0
ad_ip_instance xlslice cs12_zero_count_slice
ad_ip_parameter cs12_zero_count_slice CONFIG.DIN_FROM 0
ad_ip_parameter cs12_zero_count_slice CONFIG.DIN_TO 0
ad_connect axi_ad9361/up_adc_gpio_out cs12_zero_count_slice/Din

### CHANNEL 0 ###

create_bd_cell -type module -reference cs12_8mux cs12_8mux_chan0

# Inputs
ad_connect util_ad9361_adc_fifo/dout_enable_0 cs12_8mux_chan0/Enable0
ad_connect util_ad9361_adc_fifo/dout_enable_1 cs12_8mux_chan0/Enable1
ad_connect $rx_i_data cs12_8mux_chan0/I0
ad_connect $rx_q_data cs12_8mux_chan0/Q0

ad_connect $rx_valid cs12_8mux_chan0/valid_in
ad_connect cs12_8mux_chan0/clk util_ad9361_adc_fifo/dout_clk
ad_connect cs12_8mux_chan0/rst_n util_ad9361_adc_fifo/dout_rstn
ad_connect cs12_zero_count_slice/Dout cs12_8mux_chan0/zero_count

# Outputs (data routed through cs12_sync_frame: inserts a CS12 sync burst every period)
create_bd_cell -type module -reference cs12_sync_frame cs12_sync_chan0
ad_connect cs12_sync_chan0/clk           util_ad9361_adc_fifo/dout_clk
ad_connect cs12_sync_chan0/rst_n         util_ad9361_adc_fifo/dout_rstn
ad_connect util_ad9361_adc_fifo/dout_enable_0 cs12_sync_chan0/Enable0
ad_connect util_ad9361_adc_fifo/dout_enable_1 cs12_sync_chan0/Enable1
ad_connect cs12_8mux_chan0/frame_start   cs12_sync_chan0/frame_start
ad_connect cs12_8mux_chan0/valid_out     cs12_sync_chan0/valid_in
ad_connect cs12_8mux_chan0/data_out0     cs12_sync_chan0/data_in0
ad_connect cs12_8mux_chan0/data_out1     cs12_sync_chan0/data_in1
ad_connect cs12_sync_chan0/data_out0     util_ad9361_adc_pack/fifo_wr_data_0
ad_connect cs12_sync_chan0/data_out1     util_ad9361_adc_pack/fifo_wr_data_1
ad_connect cs12_8mux_chan0/Enable_O1 util_ad9361_adc_pack/enable_0
ad_connect cs12_8mux_chan0/Enable_O2 util_ad9361_adc_pack/enable_1


### CHANNEL 1 ###

create_bd_cell -type module -reference cs12_8mux cs12_8mux_chan1

# Inputs
ad_connect util_ad9361_adc_fifo/dout_enable_2 cs12_8mux_chan1/Enable0
ad_connect util_ad9361_adc_fifo/dout_enable_3 cs12_8mux_chan1/Enable1
ad_connect util_ad9361_adc_fifo/dout_data_2 cs12_8mux_chan1/I0
ad_connect util_ad9361_adc_fifo/dout_data_3 cs12_8mux_chan1/Q0

ad_connect $rx_valid cs12_8mux_chan1/valid_in
ad_connect cs12_8mux_chan1/clk util_ad9361_adc_fifo/dout_clk
ad_connect cs12_8mux_chan1/rst_n util_ad9361_adc_fifo/dout_rstn
ad_connect cs12_zero_count_slice/Dout cs12_8mux_chan1/zero_count

# Outputs (data routed through cs12_sync_frame: inserts a CS12 sync burst every period)
create_bd_cell -type module -reference cs12_sync_frame cs12_sync_chan1
ad_connect cs12_sync_chan1/clk           util_ad9361_adc_fifo/dout_clk
ad_connect cs12_sync_chan1/rst_n         util_ad9361_adc_fifo/dout_rstn
ad_connect util_ad9361_adc_fifo/dout_enable_2 cs12_sync_chan1/Enable0
ad_connect util_ad9361_adc_fifo/dout_enable_3 cs12_sync_chan1/Enable1
ad_connect cs12_8mux_chan1/frame_start   cs12_sync_chan1/frame_start
ad_connect cs12_8mux_chan1/valid_out     cs12_sync_chan1/valid_in
ad_connect cs12_8mux_chan1/data_out0     cs12_sync_chan1/data_in0
ad_connect cs12_8mux_chan1/data_out1     cs12_sync_chan1/data_in1
ad_connect cs12_sync_chan1/data_out0     util_ad9361_adc_pack/fifo_wr_data_2
ad_connect cs12_sync_chan1/data_out1     util_ad9361_adc_pack/fifo_wr_data_3
ad_connect cs12_8mux_chan1/Enable_O1 util_ad9361_adc_pack/enable_2
ad_connect cs12_8mux_chan1/Enable_O2 util_ad9361_adc_pack/enable_3

# OR BETWEEN 2 CHANNELS
ad_ip_instance util_vector_logic channels_or [list \
	  C_OPERATION {or} \
	  C_SIZE 1]
ad_connect cs12_8mux_chan0/valid_out channels_or/Op1
ad_connect cs12_8mux_chan1/valid_out channels_or/Op2
ad_connect channels_or/Res util_ad9361_adc_pack/fifo_wr_en