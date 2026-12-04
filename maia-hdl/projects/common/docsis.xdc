# The DAC GPIO mode bits (clk_fpga_0) enter the RX muxes (divclk) through 2-flop ASYNC_REG synchronisers; the
# first flop's input is not a timed path. (The LTE build failed timing on exactly this path into lte_rx_mux_0.)
set_false_path -quiet -to [get_pins -quiet -hierarchical -filter {NAME =~ *docsis_rx_mux_0/inst/en_s_reg[0]/D}]
set_false_path -quiet -to [get_pins -quiet -hierarchical -filter {NAME =~ *lte_rx_mux_0/inst/en_s_reg[0]/D}]
