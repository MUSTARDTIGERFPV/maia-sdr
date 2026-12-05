// tezuka_slot module `blank`: every output idle. The shell bypasses TX and RX, its AXI-Lite guard answers the
// module window itself (after its timeout), and ADC register 0xB8 shows the shell magic. This is the recovery
// module and what the slot holds when nothing is needed.

`timescale 1ns/100ps

module slot_rm (
`include "slot_socket_ports.vh"
);
  assign s_tx_tready = 1'b0;
  assign m_dac_tdata = 64'd0;
  assign m_dac_tvalid = 1'b0;
  assign tx_active = 1'b0;
  assign m_rx_tdata = 64'd0;
  assign m_rx_tvalid = 1'b0;
  assign rx_active = 1'b0;
  assign tb_sync = 1'b0;
  assign id = 32'd0;
  assign s_axil_awready = 1'b0;
  assign s_axil_wready = 1'b0;
  assign s_axil_bresp = 2'b00;
  assign s_axil_bvalid = 1'b0;
  assign s_axil_arready = 1'b0;
  assign s_axil_rdata = 32'd0;
  assign s_axil_rresp = 2'b00;
  assign s_axil_rvalid = 1'b0;
`include "slot_tieoff_optional.vh"
endmodule
