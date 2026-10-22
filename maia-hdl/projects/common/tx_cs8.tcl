# TX packed-int8 (cs8), see tx_cs8_unpack.v. Mode bit: axi_ad9361 up_dac_gpio_out bit 8 (bits 0-3 are txfir/dvb).
# Inserted after everything else on the TX path (dvb / txfir included), between axi_ad9361_dac_fifo and
# axi_ad9361; also gates the Q enable that the FIFO / upack see. Source this last.
ad_disconnect axi_ad9361_dac_fifo/dout_data_0 axi_ad9361/dac_data_i0
ad_disconnect axi_ad9361_dac_fifo/dout_data_1 axi_ad9361/dac_data_q0
ad_disconnect axi_ad9361_dac_fifo/dout_enable_1 axi_ad9361/dac_enable_q0

create_bd_cell -type module -reference tx_cs8_unpack tx_cs8_unpack_0

ad_ip_instance xlslice tx_cs8_slice
ad_ip_parameter tx_cs8_slice CONFIG.DIN_WIDTH 32
ad_ip_parameter tx_cs8_slice CONFIG.DIN_FROM 8
ad_ip_parameter tx_cs8_slice CONFIG.DIN_TO 8
ad_connect axi_ad9361/up_dac_gpio_out tx_cs8_slice/Din
ad_connect tx_cs8_slice/Dout tx_cs8_unpack_0/cs8_en

ad_connect axi_ad9361/l_clk                  tx_cs8_unpack_0/clk
ad_connect axi_ad9361/dac_enable_i0          tx_cs8_unpack_0/enable_i0
ad_connect axi_ad9361/dac_enable_q0          tx_cs8_unpack_0/enable_q0
ad_connect tx_cs8_unpack_0/enable_q0_fifo    axi_ad9361_dac_fifo/dout_enable_1
ad_connect axi_ad9361_dac_fifo/dout_data_0   tx_cs8_unpack_0/I0
ad_connect axi_ad9361_dac_fifo/dout_data_1   tx_cs8_unpack_0/Q0
ad_connect tx_cs8_unpack_0/data_out_i axi_ad9361/dac_data_i0
ad_connect tx_cs8_unpack_0/data_out_q axi_ad9361/dac_data_q0
