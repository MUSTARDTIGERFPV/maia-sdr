// tezuka_slot module `lte`: the PlutoSky LTE fronthaul (plutosky-lte docs/fronthaul.md) on the slot socket.
//
// Same blocks and settings as lte.tcl + ofdm.tcl in the flat LTE image: ofdm_mod with its 4096-point inverse xfft
// (the timed downlink modulator, also the HDZero OFDM modulator), lte_ul with its 2048-point forward xfft. What the
// flat image had around them is the shell's now: the DMA-side and DAC-side FIFOs, the RX1 crossing FIFO
// (ul_in_fifo), the record FIFO (ul_out_fifo) and lte_rx_mux. The host interface is unchanged:
//   DAC GPIO bit 9  ofdm_mod: the TX stream is commands (tx_active); clear: the shell passes TX through
//   DAC GPIO bit 10 lte_ul: the RX DMA gets records (rx_active); clear: the shell's packed samples
// Bit 8 (TX cs8) stays in the shell and must be clear for LTE, as before.

`timescale 1ns/100ps

module slot_rm (
`include "slot_socket_ports.vh"
);
  localparam [31:0] MODULE_ID = 32'h4C544501;   // "LTE", version 1
  localparam [10:0] OFIFO_DEPTH = 11'd1024;     // lte_ul's room check assumes the flat image's 1024-beat FIFO

  // the two mode bits, delayed like the blocks' own synchronisers, and idle in reset
  reg [1:0] tx_en_d = 2'b00, rx_en_d = 2'b00;
  always @(posedge clk) begin
    tx_en_d <= {tx_en_d[0], gpio_dac[9]  & rstn};
    rx_en_d <= {rx_en_d[0], gpio_dac[10] & rstn};
  end
  assign tx_active = tx_en_d[1];
  assign rx_active = rx_en_d[1];

  // ---------------------------------------------------------------- downlink: ofdm_mod + inverse xfft
  wire [31:0] dl_cfg_tdata;  wire dl_cfg_tvalid, dl_cfg_tready;
  wire [31:0] dl_in_tdata;   wire dl_in_tvalid, dl_in_tready, dl_in_tlast;
  wire [63:0] dl_out_tdata;  wire dl_out_tvalid, dl_out_tready;
  wire        dl_fft_aresetn;
  wire        tb_start, tb_run, ulcfg_we;
  wire [7:0]  ulcfg_addr;
  wire [31:0] ulcfg_data, rx_cnt, dl_late, dl_starve;

  ofdm_mod u_ofdm (
    .clk(clk), .resetn(rstn), .enable(gpio_dac[9]),
    .s_axis_tdata(s_tx_tdata), .s_axis_tvalid(s_tx_tvalid), .s_axis_tready(s_tx_tready),
    .m_axis_tdata(m_dac_tdata), .m_axis_tvalid(m_dac_tvalid), .m_axis_tready(m_dac_tready),
    .fft_cfg_tdata(dl_cfg_tdata), .fft_cfg_tvalid(dl_cfg_tvalid), .fft_cfg_tready(dl_cfg_tready),
    .fft_in_tdata(dl_in_tdata), .fft_in_tvalid(dl_in_tvalid), .fft_in_tlast(dl_in_tlast),
    .fft_in_tready(dl_in_tready),
    .fft_out_tdata(dl_out_tdata), .fft_out_tvalid(dl_out_tvalid), .fft_out_tready(dl_out_tready),
    .fft_aresetn(dl_fft_aresetn),
    .tb_start(tb_start), .tb_run(tb_run), .rx_cnt(rx_cnt),
    .ulcfg_we(ulcfg_we), .ulcfg_addr(ulcfg_addr), .ulcfg_data(ulcfg_data),
    .dl_late(dl_late), .dl_starve(dl_starve));

  ofdm_fft u_ofdm_fft (
    .aclk(clk), .aresetn(dl_fft_aresetn),
    .s_axis_config_tdata(dl_cfg_tdata), .s_axis_config_tvalid(dl_cfg_tvalid),
    .s_axis_config_tready(dl_cfg_tready),
    .s_axis_data_tdata(dl_in_tdata), .s_axis_data_tvalid(dl_in_tvalid), .s_axis_data_tready(dl_in_tready),
    .s_axis_data_tlast(dl_in_tlast),
    .m_axis_data_tdata(dl_out_tdata), .m_axis_data_tvalid(dl_out_tvalid), .m_axis_data_tready(dl_out_tready),
    .m_axis_data_tlast(),
    .event_frame_started(), .event_tlast_unexpected(), .event_tlast_missing(),
    .event_status_channel_halt(), .event_data_in_channel_halt(), .event_data_out_channel_halt());

  // ---------------------------------------------------------------- uplink: lte_ul + forward xfft
  wire [15:0] ul_cfg_tdata;  wire ul_cfg_tvalid, ul_cfg_tready;
  wire [31:0] ul_in_tdata;   wire ul_in_tvalid, ul_in_tready, ul_in_tlast;
  wire [63:0] ul_out_tdata;  wire ul_out_tvalid, ul_out_tready;
  wire        ul_fft_aresetn;
  wire [10:0] ofifo_count = (m_rx_room >= {5'd0, OFIFO_DEPTH}) ? 11'd0 : OFIFO_DEPTH - m_rx_room[10:0];

  lte_ul u_ul (
    .clk(clk), .resetn(rstn), .enable(gpio_dac[10]),
    .s_axis_tdata(s_adc_tdata[31:0]), .s_axis_tvalid(s_adc_tvalid), .s_axis_tready(),
    .m_axis_tdata(m_rx_tdata), .m_axis_tvalid(m_rx_tvalid), .m_axis_tready(m_rx_tready),
    .ofifo_count(ofifo_count),
    .tb_start(tb_start), .tb_run(tb_run),
    .cfg_we(ulcfg_we), .cfg_addr(ulcfg_addr), .cfg_data(ulcfg_data),
    .rx_cnt(rx_cnt), .dl_late(dl_late), .dl_starve(dl_starve),
    .fft_cfg_tdata(ul_cfg_tdata), .fft_cfg_tvalid(ul_cfg_tvalid), .fft_cfg_tready(ul_cfg_tready),
    .fft_in_tdata(ul_in_tdata), .fft_in_tvalid(ul_in_tvalid), .fft_in_tlast(ul_in_tlast),
    .fft_in_tready(ul_in_tready),
    .fft_out_tdata(ul_out_tdata), .fft_out_tvalid(ul_out_tvalid), .fft_out_tready(ul_out_tready),
    .fft_aresetn(ul_fft_aresetn));

  ul_fft u_ul_fft (
    .aclk(clk), .aresetn(ul_fft_aresetn),
    .s_axis_config_tdata(ul_cfg_tdata), .s_axis_config_tvalid(ul_cfg_tvalid),
    .s_axis_config_tready(ul_cfg_tready),
    .s_axis_data_tdata(ul_in_tdata), .s_axis_data_tvalid(ul_in_tvalid), .s_axis_data_tready(ul_in_tready),
    .s_axis_data_tlast(ul_in_tlast),
    .m_axis_data_tdata(ul_out_tdata), .m_axis_data_tvalid(ul_out_tvalid), .m_axis_data_tready(ul_out_tready),
    .m_axis_data_tlast(),
    .event_frame_started(), .event_tlast_unexpected(), .event_tlast_missing(),
    .event_status_channel_halt(), .event_data_in_channel_halt(), .event_data_out_channel_halt());

  // ---------------------------------------------------------------- identity, unused socket outputs
  assign id = MODULE_ID;
  assign tb_sync = 1'b0;   // the fronthaul keeps its own timebase (RUN zeroes tx_cnt and rx_cnt together)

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
