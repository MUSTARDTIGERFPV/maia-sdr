// tezuka_slot module `docsis`: the PlutoSky CMTS (plutosky-cmts docs/fpga_interface.md) on the slot socket.
//
// j83b_mod (J.83B 256-QAM downstream) and us_capture (DOCSIS upstream capture), wired as docsis.tcl wires them in
// the flat image, minus what the shell owns now (docsis_in_fifo, docsis_out_fifo, docsis_rx_mux, the ID constant).
// The host interface is unchanged: DAC GPIO bit 11 = DOCSIS mode (tx_active and rx_active; bits 8-10 must be
// clear), and ADC register 0xB8 reads 0xD0C51501 while the module is in the slot.

`timescale 1ns/100ps

module slot_rm (
`include "slot_socket_ports.vh"
);
  localparam [31:0] MODULE_ID = 32'hD0C51501;   // the CMTS bitstream ID, interface version 1
  localparam [10:0] OFIFO_DEPTH = 11'd1024;

  reg [1:0] en_d = 2'b00;
  always @(posedge clk) en_d <= {en_d[0], gpio_dac[11] & rstn};
  assign tx_active = en_d[1];
  assign rx_active = en_d[1];

  wire        adc_tick, tb_start, tb_run, cfg_we, win_we;
  wire [31:0] ts_int, ts_frac, cfg_data, win_start, win_len, st_sent, st_underruns, st_fifo_fill;
  wire [7:0]  cfg_addr, win_id;
  wire [10:0] ofifo_count = (m_rx_room >= {5'd0, OFIFO_DEPTH}) ? 11'd0 : OFIFO_DEPTH - m_rx_room[10:0];

  j83b_mod u_j83b (
    .clk(clk), .resetn(rstn), .enable(gpio_dac[11]),
    .s_axis_tdata(s_tx_tdata), .s_axis_tvalid(s_tx_tvalid), .s_axis_tready(s_tx_tready),
    .m_axis_tdata(m_dac_tdata), .m_axis_tvalid(m_dac_tvalid), .m_axis_tready(m_dac_tready),
    .adc_tick(adc_tick), .tb_start(tb_start), .tb_run(tb_run), .ts_int(ts_int), .ts_frac(ts_frac),
    .pcr_base(), .pcr_ext(), .adc_count(),
    .cfg_we(cfg_we), .cfg_addr(cfg_addr), .cfg_data(cfg_data),
    .win_we(win_we), .win_id(win_id), .win_start(win_start), .win_len(win_len),
    .st_sent(st_sent), .st_underruns(st_underruns), .st_fifo_fill(st_fifo_fill));

  us_capture u_us (
    .clk(clk), .resetn(rstn), .enable(gpio_dac[11]),
    .s_axis_tdata(s_adc_tdata[31:0]), .s_axis_tvalid(s_adc_tvalid), .s_axis_tready(),
    .m_axis_tdata(m_rx_tdata), .m_axis_tvalid(m_rx_tvalid), .m_axis_tready(m_rx_tready),
    .ofifo_count(ofifo_count),
    .adc_tick(adc_tick), .tb_start(tb_start), .tb_run(tb_run), .ts_int(ts_int), .ts_frac(ts_frac),
    .cfg_we(cfg_we), .cfg_addr(cfg_addr), .cfg_data(cfg_data),
    .win_we(win_we), .win_id(win_id), .win_start(win_start), .win_len(win_len),
    .st_sent(st_sent), .st_underruns(st_underruns), .st_fifo_fill(st_fifo_fill));

  assign id = MODULE_ID;
  assign tb_sync = 1'b0;   // j83b_mod keeps its own timebase, stepped by us_capture's ADC ticks

  slot_id_rom #(.MODULE_ID(MODULE_ID)) u_id (
    .clk(clk), .rstn(rstn),
    .s_axil_awaddr(s_axil_awaddr), .s_axil_awvalid(s_axil_awvalid), .s_axil_awready(s_axil_awready),
    .s_axil_wdata(s_axil_wdata), .s_axil_wstrb(s_axil_wstrb), .s_axil_wvalid(s_axil_wvalid),
    .s_axil_wready(s_axil_wready), .s_axil_bresp(s_axil_bresp), .s_axil_bvalid(s_axil_bvalid),
    .s_axil_bready(s_axil_bready), .s_axil_araddr(s_axil_araddr), .s_axil_arvalid(s_axil_arvalid),
    .s_axil_arready(s_axil_arready), .s_axil_rdata(s_axil_rdata), .s_axil_rresp(s_axil_rresp),
    .s_axil_rvalid(s_axil_rvalid), .s_axil_rready(s_axil_rready));

`include "slot_tieoff_optional.vh"
endmodule
