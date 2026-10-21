# TX packed-int8 (cs8): enabling only TX voltage0 makes the DMA carry I (low byte) and Q (high byte) in one
# 16-bit word per sample, halving TX bandwidth like the RX cs12_8mux. Inserted after everything else on the
# TX path (dvb / txfir included), between axi_ad9361_dac_fifo and axi_ad9361. Source this last.
ad_disconnect axi_ad9361_dac_fifo/dout_data_0 axi_ad9361/dac_data_i0
ad_disconnect axi_ad9361_dac_fifo/dout_data_1 axi_ad9361/dac_data_q0

create_bd_cell -type module -reference tx_cs8_unpack tx_cs8_unpack_0

ad_connect axi_ad9361_dac_fifo/dout_enable_0 tx_cs8_unpack_0/enable_i0
ad_connect axi_ad9361_dac_fifo/dout_enable_1 tx_cs8_unpack_0/enable_q0
ad_connect axi_ad9361_dac_fifo/dout_data_0   tx_cs8_unpack_0/I0
ad_connect axi_ad9361_dac_fifo/dout_data_1   tx_cs8_unpack_0/Q0
ad_connect tx_cs8_unpack_0/data_out_i axi_ad9361/dac_data_i0
ad_connect tx_cs8_unpack_0/data_out_q axi_ad9361/dac_data_q0
