// ***************************************************************************
// ***************************************************************************
// Copyright (C) 2014-2023 Analog Devices, Inc. All rights reserved.
//
// In this HDL repository, there are many different and unique modules, consisting
// of various HDL (Verilog or VHDL) components. The individual modules are
// developed independently, and may be accompanied by separate and unique license
// terms.
//
// The user should read each of these license terms, and understand the
// freedoms and responsibilities that he or she has by using this source/core.
//
// This core is distributed in the hope that it will be useful, but WITHOUT ANY
// WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
// A PARTICULAR PURPOSE.
//
// Redistribution and use of source or resulting binaries, with or without modification
// of this file, are permitted under one of the following two license terms:
//
//   1. The GNU General Public License version 2 as published by the
//      Free Software Foundation, which can be found in the top level directory
//      of this repository (LICENSE_GPL2), and also online at:
//      <https://www.gnu.org/licenses/old-licenses/gpl-2.0.html>
//
// OR
//
//   2. An ADI specific BSD license, which can be found in the top level directory
//      of this repository (LICENSE_ADIBSD), and also on-line at:
//      https://github.com/analogdevicesinc/hdl/blob/master/LICENSE_ADIBSD
//      This will allow to generate bit files and not release the source code,
//      as long as it attaches to an ADI device.
//
// ***************************************************************************
// ***************************************************************************
// Modified by Christos Nikolaou (SV1EIA) 2026.
// Christos Nikolaou can be reached by email at : sv1eia@gmail.com

`timescale 1ns/100ps
`ifndef SLOT_BUILD
`define SLOT_BUILD 32'h0
`endif

// tezuka_slot: plutoskyr2 top with the slot shell and the reconfigurable partition u_slot.
module system_top (
  output          MDIO_PHY_mdc,
  inout           MDIO_PHY_mdio_io,
  input [3:0]     RGMII_rd,
  input           RGMII_rx_ctl,
  input           RGMII_rxc,
  output [3:0]    RGMII_td,
  output          RGMII_tx_ctl,
  output          RGMII_txc,

  inout   [14:0]  ddr_addr,
  inout   [ 2:0]  ddr_ba,
  inout           ddr_cas_n,
  inout           ddr_ck_n,
  inout           ddr_ck_p,
  inout           ddr_cke,
  inout           ddr_cs_n,
  inout   [ 3:0]  ddr_dm,
  inout   [31:0]  ddr_dq,
  inout   [ 3:0]  ddr_dqs_n,
  inout   [ 3:0]  ddr_dqs_p,
  inout           ddr_odt,
  inout           ddr_ras_n,
  inout           ddr_reset_n,
  inout           ddr_we_n,

  inout           fixed_io_ddr_vrn,
  inout           fixed_io_ddr_vrp,
  inout   [53:0]  fixed_io_mio,
  inout           fixed_io_ps_clk,
  inout           fixed_io_ps_porb,
  inout           fixed_io_ps_srstb,

  inout           iic_scl,
  inout           iic_sda,

  input           rx_clk_in_p,
  input           rx_clk_in_n,
  input           rx_frame_in_p,
  input           rx_frame_in_n,
  input   [ 5:0]  rx_data_in_p,
  input   [ 5:0]  rx_data_in_n,
  output          tx_clk_out_p,
  output          tx_clk_out_n,
  output          tx_frame_out_p,
  output          tx_frame_out_n,
  output  [ 5:0]  tx_data_out_p,
  output  [ 5:0]  tx_data_out_n,

  output          enable,
  output          txnrx,

  inout           gpio_resetb,
  inout           gpio_en_agc,
  inout   [ 3:0]  gpio_ctl,
  inout   [ 7:0]  gpio_status,

  output          spi_csn,
  output          spi_clk,
  output          spi_mosi,
  input           spi_miso,

  output          pl_spi_clk_o,
  output          pl_spi_mosi,
  input           pl_spi_miso,
  
  output   	  pll_le,
  output          pll_clk,
  output          pll_mosi,
  input           pll_muxout,
  input           i_clk
 
  

);

  // internal signals

  wire    [63:0]  gpio_i;
  wire    [63:0]  gpio_o;
  wire    [63:0]  gpio_t;

  // tezuka_slot: block design <-> slot shell <-> reconfigurable partition (common/slot/slot_shell.v)
  wire          slot_clk, slot_resetn, slot_samp_clk, slot_samp_resetn;
  wire  [31:0]  s0_awaddr, s0_wdata, s0_araddr, s0_rdata, s1_awaddr, s1_wdata, s1_araddr, s1_rdata;
  wire  [ 3:0]  s0_wstrb, s1_wstrb;
  wire  [ 1:0]  s0_bresp, s0_rresp, s1_bresp, s1_rresp;
  wire          s0_awvalid, s0_awready, s0_wvalid, s0_wready, s0_bvalid, s0_bready;
  wire          s0_arvalid, s0_arready, s0_rvalid, s0_rready;
  wire          s1_awvalid, s1_awready, s1_wvalid, s1_wready, s1_bvalid, s1_bready;
  wire          s1_arvalid, s1_arready, s1_rvalid, s1_rready;
  wire  [63:0]  txdma_tdata, upack_data, adc_data, cp_data, dma_data;
  wire          txdma_tvalid, txdma_tready, upack_valid, upack_ready, upack_rd_en, adc_valid;
  wire          cp_en, cp_ovf, dma_en, dma_ovf;
  wire  [31:0]  gpio_dac, gpio_adc, adc_gpio_id;

  // instantiations
  assign gpio_i[16:14] = gpio_o[16:14]; //Reserved
  // ADF4001 reference control (EMIO, Linux gpio 54 + n):
  //   o[32] force external, o[34] force internal, neither: automatic
  //   i[33] 10 MHz present, i[35] charge pump active, i[51:36] edge count,
  //   i[52] PLL locked, i[54:53] controller state
  //   (0 absent, 1 acquire, 2 locked, 3 recheck); see ADF4001_refctl.v
  wire          ref_present;
  wire          ref_window;
  wire          ref_good;
  wire          ref_locked;
  wire  [1:0]   ref_state;
  wire          ref_present_out;
  wire          pll_cp_active;
  wire  [1:0]   pll_mux_is;
  wire          pll_cfg_done;
  wire          ref_cp_req;
  wire  [1:0]   ref_mux_req;
  wire          ref_det_enable;
  wire  [15:0]  ref_count;

  assign gpio_i[63:55] = gpio_o[63:55];
  assign gpio_i[54:53] = ref_state;
  assign gpio_i[52]    = ref_locked;
  assign gpio_i[51:36] = ref_count;
  assign gpio_i[35]    = pll_cp_active;
  assign gpio_i[34]    = gpio_o[34];
  assign gpio_i[33]    = ref_present_out;
  assign gpio_i[32:31] = gpio_o[32:31];
  
 
ad_iobuf #(
    .DATA_WIDTH(26)
  ) i_iobuf (
    .dio_t ({gpio_t[26:22],gpio_t[13:0]}),
    .dio_i ({gpio_o[26:22],gpio_o[13:0]}),
    .dio_o ({gpio_i[26:22],gpio_i[13:0]}),
    .dio_p ({ 
              
              
              gpio_resetb,        // 13:13
              gpio_en_agc,        // 12:12
              gpio_ctl,           // 11: 8
              gpio_status}));     //  7: 0



  system_wrapper i_system_wrapper (
    .MDIO_PHY_mdc(MDIO_PHY_mdc),
    .MDIO_PHY_mdio_io(MDIO_PHY_mdio_io),
    .RGMII_rd(RGMII_rd),
    .RGMII_rx_ctl(RGMII_rx_ctl),
    .RGMII_rxc(RGMII_rxc),
    .RGMII_td(RGMII_td),
    .RGMII_tx_ctl(RGMII_tx_ctl),
    .RGMII_txc(RGMII_txc),

    .ddr_addr (ddr_addr),
    .ddr_ba (ddr_ba),
    .ddr_cas_n (ddr_cas_n),
    .ddr_ck_n (ddr_ck_n),
    .ddr_ck_p (ddr_ck_p),
    .ddr_cke (ddr_cke),
    .ddr_cs_n (ddr_cs_n),
    .ddr_dm (ddr_dm),
    .ddr_dq (ddr_dq),
    .ddr_dqs_n (ddr_dqs_n),
    .ddr_dqs_p (ddr_dqs_p),
    .ddr_odt (ddr_odt),
    .ddr_ras_n (ddr_ras_n),
    .ddr_reset_n (ddr_reset_n),
    .ddr_we_n (ddr_we_n),
    .enable (enable),
    .fixed_io_ddr_vrn (fixed_io_ddr_vrn),
    .fixed_io_ddr_vrp (fixed_io_ddr_vrp),
    .fixed_io_mio (fixed_io_mio),
    .fixed_io_ps_clk (fixed_io_ps_clk),
    .fixed_io_ps_porb (fixed_io_ps_porb),
    .fixed_io_ps_srstb (fixed_io_ps_srstb),
    .gpio_i (gpio_i),
    .gpio_o (gpio_o),
    .gpio_t (gpio_t),
    .rx_clk_in_p (rx_clk_in_p),
    .rx_clk_in_n (rx_clk_in_n),
    .rx_data_in_p (rx_data_in_p),
    .rx_data_in_n (rx_data_in_n),
    .rx_frame_in_p (rx_frame_in_p),
    .rx_frame_in_n (rx_frame_in_n),

    .spi0_clk_i (1'b0),
    .spi0_clk_o (spi_clk),
    .spi0_csn_0_o (spi_csn),
    .spi0_csn_1_o (),
    .spi0_csn_2_o (),
    .spi0_csn_i (1'b1),
    .spi0_sdi_i (spi_miso),
    .spi0_sdo_i (1'b0),
    .spi0_sdo_o (spi_mosi),
    
    .tx_clk_out_p (tx_clk_out_p),
    .tx_clk_out_n (tx_clk_out_n),
    .tx_data_out_p (tx_data_out_p),
    .tx_data_out_n (tx_data_out_n),
    .tx_frame_out_p (tx_frame_out_p),
    .tx_frame_out_n (tx_frame_out_n),
    .txnrx (txnrx),
    .up_enable (gpio_o[15]),
    .up_txnrx (gpio_o[16]),

    // tezuka_slot: everything the slot shell needs from the block design
    .slot_clk (slot_clk),
    .slot_resetn (slot_resetn),
    .slot_samp_clk (slot_samp_clk),
    .slot_samp_resetn (slot_samp_resetn),
    .m_axi_slot_awaddr (s0_awaddr), .m_axi_slot_awprot (), .m_axi_slot_awvalid (s0_awvalid),
    .m_axi_slot_awready (s0_awready), .m_axi_slot_wdata (s0_wdata), .m_axi_slot_wstrb (s0_wstrb),
    .m_axi_slot_wvalid (s0_wvalid), .m_axi_slot_wready (s0_wready), .m_axi_slot_bresp (s0_bresp),
    .m_axi_slot_bvalid (s0_bvalid), .m_axi_slot_bready (s0_bready), .m_axi_slot_araddr (s0_araddr),
    .m_axi_slot_arprot (), .m_axi_slot_arvalid (s0_arvalid), .m_axi_slot_arready (s0_arready),
    .m_axi_slot_rdata (s0_rdata), .m_axi_slot_rresp (s0_rresp), .m_axi_slot_rvalid (s0_rvalid),
    .m_axi_slot_rready (s0_rready),
    .m_axi_slot_dvb_awaddr (s1_awaddr), .m_axi_slot_dvb_awprot (), .m_axi_slot_dvb_awvalid (s1_awvalid),
    .m_axi_slot_dvb_awready (s1_awready), .m_axi_slot_dvb_wdata (s1_wdata), .m_axi_slot_dvb_wstrb (s1_wstrb),
    .m_axi_slot_dvb_wvalid (s1_wvalid), .m_axi_slot_dvb_wready (s1_wready), .m_axi_slot_dvb_bresp (s1_bresp),
    .m_axi_slot_dvb_bvalid (s1_bvalid), .m_axi_slot_dvb_bready (s1_bready), .m_axi_slot_dvb_araddr (s1_araddr),
    .m_axi_slot_dvb_arprot (), .m_axi_slot_dvb_arvalid (s1_arvalid), .m_axi_slot_dvb_arready (s1_arready),
    .m_axi_slot_dvb_rdata (s1_rdata), .m_axi_slot_dvb_rresp (s1_rresp), .m_axi_slot_dvb_rvalid (s1_rvalid),
    .m_axi_slot_dvb_rready (s1_rready),
    .slot_txdma_tdata (txdma_tdata),
    .slot_txdma_tvalid (txdma_tvalid),
    .slot_txdma_tready (txdma_tready),
    .slot_upack_data (upack_data),
    .slot_upack_valid (upack_valid),
    .slot_upack_ready (upack_ready),
    .slot_upack_rd_en (upack_rd_en),
    .slot_adc_data (adc_data),
    .slot_adc_valid (adc_valid),
    .slot_cp_en (cp_en),
    .slot_cp_data (cp_data),
    .slot_cp_ovf (cp_ovf),
    .slot_dma_en (dma_en),
    .slot_dma_data (dma_data),
    .slot_dma_ovf (dma_ovf),
    .slot_gpio_dac (gpio_dac),
    .slot_gpio_adc (gpio_adc),
    .slot_gpio_adc_in (adc_gpio_id)
    
    
  );

  reg [2:0] cnt; 
reg adf4001_spi_clk;
always @(posedge i_clk) begin
    cnt <= cnt + 1'b1;          
    if(cnt == 3'd3) adf4001_spi_clk <= 1'b1;
    else if(cnt == 3'd7) begin 
        adf4001_spi_clk <= 1'b0;
        cnt <= 3'b0;
    end
end

// init_done is produced on the 5 MHz SPI clock (a divided copy of i_clk):
// two flops bring it into the i_clk domain.
(* ASYNC_REG = "TRUE" *) reg [1:0] cfg_done_sync = 2'b00;
always @(posedge i_clk)
    cfg_done_sync <= {cfg_done_sync[0], pll_cfg_done};

ADF4001_init ADF4001_INIT_U(
//系统时钟复位
	.clk            (adf4001_spi_clk),
	.rst_n          (1'b1),
	.ext_ref_en     (ref_cp_req),
	.mux_sel        (ref_mux_req),
	.cp_active      (pll_cp_active),
	.mux_is         (pll_mux_is),
	.init_done      (pll_cfg_done),

	.SPI_LE         (pll_le   ),
	.SPI_SCLK       (pll_clk  ),
	.SPI_MOSI       (pll_mosi )
);

ADF4001_refdet i_adf4001_refdet (
	.clk            (i_clk),
	.muxout         (pll_muxout),
	.enable         (ref_det_enable),
	.present        (ref_present),
	.count          (ref_count),
	.window         (ref_window),
	.good           (ref_good)
);

ADF4001_refctl i_adf4001_refctl (
	.clk            (i_clk),
	.force_ext      (gpio_o[32]),
	.force_int      (gpio_o[34]),
	.det_present    (ref_present),
	.det_window     (ref_window),
	.det_good       (ref_good),
	.muxout         (pll_muxout),
	.cfg_applied    (cfg_done_sync[1] & (pll_mux_is == ref_mux_req)),
	.cp_en          (ref_cp_req),
	.mux_sel        (ref_mux_req),
	.det_enable     (ref_det_enable),
	.present        (ref_present_out),
	.locked         (ref_locked),
	.state          (ref_state)
);

  // ---------------------------------------------------------------- tezuka_slot: shell + partition
  wire          rp_clk;
  wire          rp_rstn;
  wire [63:0]   rp_s_tx_tdata;
  wire          rp_s_tx_tvalid;
  wire          rp_s_tx_tready;
  wire [63:0]   rp_m_dac_tdata;
  wire          rp_m_dac_tvalid;
  wire          rp_m_dac_tready;
  wire          rp_tx_active;
  wire [63:0]   rp_s_adc_tdata;
  wire          rp_s_adc_tvalid;
  wire [47:0]   rp_s_adc_tuser;
  wire [63:0]   rp_m_rx_tdata;
  wire          rp_m_rx_tvalid;
  wire          rp_m_rx_tready;
  wire [15:0]   rp_m_rx_room;
  wire          rp_rx_active;
  wire [47:0]   rp_dac_cnt;
  wire          rp_tb_sync;
  wire [31:0]   rp_gpio_dac;
  wire [31:0]   rp_gpio_adc;
  wire [31:0]   rp_id;
  wire [31:0]   rp_s_axil_awaddr;
  wire          rp_s_axil_awvalid;
  wire          rp_s_axil_awready;
  wire [31:0]   rp_s_axil_wdata;
  wire [ 3:0]   rp_s_axil_wstrb;
  wire          rp_s_axil_wvalid;
  wire          rp_s_axil_wready;
  wire [ 1:0]   rp_s_axil_bresp;
  wire          rp_s_axil_bvalid;
  wire          rp_s_axil_bready;
  wire [31:0]   rp_s_axil_araddr;
  wire          rp_s_axil_arvalid;
  wire          rp_s_axil_arready;
  wire [31:0]   rp_s_axil_rdata;
  wire [ 1:0]   rp_s_axil_rresp;
  wire          rp_s_axil_rvalid;
  wire          rp_s_axil_rready;
  wire          rp_samp_clk;
  wire          rp_samp_rstn;
  wire [63:0]   rp_adc_raw_data;
  wire          rp_adc_raw_valid;
  wire [31:0]   rp_m_iq_data;
  wire          rp_m_iq_valid;
  wire [ 2:0]   rp_aux_clk;
  wire [ 2:0]   rp_aux_rstn;
  wire [ 5:0]   rp_m_axi0_awid;
  wire [31:0]   rp_m_axi0_awaddr;
  wire [ 3:0]   rp_m_axi0_awlen;
  wire [ 2:0]   rp_m_axi0_awsize;
  wire [ 1:0]   rp_m_axi0_awburst;
  wire [ 1:0]   rp_m_axi0_awlock;
  wire [ 3:0]   rp_m_axi0_awcache;
  wire [ 2:0]   rp_m_axi0_awprot;
  wire [ 3:0]   rp_m_axi0_awqos;
  wire          rp_m_axi0_awvalid;
  wire          rp_m_axi0_awready;
  wire [ 5:0]   rp_m_axi0_wid;
  wire [63:0]   rp_m_axi0_wdata;
  wire [ 7:0]   rp_m_axi0_wstrb;
  wire          rp_m_axi0_wlast;
  wire          rp_m_axi0_wvalid;
  wire          rp_m_axi0_wready;
  wire [ 5:0]   rp_m_axi0_bid;
  wire [ 1:0]   rp_m_axi0_bresp;
  wire          rp_m_axi0_bvalid;
  wire          rp_m_axi0_bready;
  wire [ 5:0]   rp_m_axi0_arid;
  wire [31:0]   rp_m_axi0_araddr;
  wire [ 3:0]   rp_m_axi0_arlen;
  wire [ 2:0]   rp_m_axi0_arsize;
  wire [ 1:0]   rp_m_axi0_arburst;
  wire [ 1:0]   rp_m_axi0_arlock;
  wire [ 3:0]   rp_m_axi0_arcache;
  wire [ 2:0]   rp_m_axi0_arprot;
  wire [ 3:0]   rp_m_axi0_arqos;
  wire          rp_m_axi0_arvalid;
  wire          rp_m_axi0_arready;
  wire [ 5:0]   rp_m_axi0_rid;
  wire [63:0]   rp_m_axi0_rdata;
  wire [ 1:0]   rp_m_axi0_rresp;
  wire          rp_m_axi0_rlast;
  wire          rp_m_axi0_rvalid;
  wire          rp_m_axi0_rready;
  wire [ 5:0]   rp_m_axi1_awid;
  wire [31:0]   rp_m_axi1_awaddr;
  wire [ 3:0]   rp_m_axi1_awlen;
  wire [ 2:0]   rp_m_axi1_awsize;
  wire [ 1:0]   rp_m_axi1_awburst;
  wire [ 1:0]   rp_m_axi1_awlock;
  wire [ 3:0]   rp_m_axi1_awcache;
  wire [ 2:0]   rp_m_axi1_awprot;
  wire [ 3:0]   rp_m_axi1_awqos;
  wire          rp_m_axi1_awvalid;
  wire          rp_m_axi1_awready;
  wire [ 5:0]   rp_m_axi1_wid;
  wire [63:0]   rp_m_axi1_wdata;
  wire [ 7:0]   rp_m_axi1_wstrb;
  wire          rp_m_axi1_wlast;
  wire          rp_m_axi1_wvalid;
  wire          rp_m_axi1_wready;
  wire [ 5:0]   rp_m_axi1_bid;
  wire [ 1:0]   rp_m_axi1_bresp;
  wire          rp_m_axi1_bvalid;
  wire          rp_m_axi1_bready;
  wire [ 5:0]   rp_m_axi1_arid;
  wire [31:0]   rp_m_axi1_araddr;
  wire [ 3:0]   rp_m_axi1_arlen;
  wire [ 2:0]   rp_m_axi1_arsize;
  wire [ 1:0]   rp_m_axi1_arburst;
  wire [ 1:0]   rp_m_axi1_arlock;
  wire [ 3:0]   rp_m_axi1_arcache;
  wire [ 2:0]   rp_m_axi1_arprot;
  wire [ 3:0]   rp_m_axi1_arqos;
  wire          rp_m_axi1_arvalid;
  wire          rp_m_axi1_arready;
  wire [ 5:0]   rp_m_axi1_rid;
  wire [63:0]   rp_m_axi1_rdata;
  wire [ 1:0]   rp_m_axi1_rresp;
  wire          rp_m_axi1_rlast;
  wire          rp_m_axi1_rvalid;
  wire          rp_m_axi1_rready;
  wire          rp_irq;
  wire [ 2:0]   rp_ctrl_in;

  slot_shell #(.BUILD(`SLOT_BUILD)) i_slot_shell (
    .clk (slot_clk), .resetn (slot_resetn), .samp_clk (slot_samp_clk), .samp_resetn (slot_samp_resetn),
    .s0_awaddr (s0_awaddr), .s0_awvalid (s0_awvalid), .s0_awready (s0_awready),
    .s0_wdata (s0_wdata), .s0_wstrb (s0_wstrb), .s0_wvalid (s0_wvalid), .s0_wready (s0_wready),
    .s0_bresp (s0_bresp), .s0_bvalid (s0_bvalid), .s0_bready (s0_bready),
    .s0_araddr (s0_araddr), .s0_arvalid (s0_arvalid), .s0_arready (s0_arready),
    .s0_rdata (s0_rdata), .s0_rresp (s0_rresp), .s0_rvalid (s0_rvalid), .s0_rready (s0_rready),
    .s1_awaddr (s1_awaddr), .s1_awvalid (s1_awvalid), .s1_awready (s1_awready),
    .s1_wdata (s1_wdata), .s1_wstrb (s1_wstrb), .s1_wvalid (s1_wvalid), .s1_wready (s1_wready),
    .s1_bresp (s1_bresp), .s1_bvalid (s1_bvalid), .s1_bready (s1_bready),
    .s1_araddr (s1_araddr), .s1_arvalid (s1_arvalid), .s1_arready (s1_arready),
    .s1_rdata (s1_rdata), .s1_rresp (s1_rresp), .s1_rvalid (s1_rvalid), .s1_rready (s1_rready),
    .txdma_tdata (txdma_tdata), .txdma_tvalid (txdma_tvalid), .txdma_tready (txdma_tready),
    .upack_data (upack_data), .upack_valid (upack_valid), .upack_ready (upack_ready),
    .upack_rd_en (upack_rd_en),
    .adc_data (adc_data), .adc_valid (adc_valid),
    .cp_en (cp_en), .cp_data (cp_data), .cp_ovf (cp_ovf),
    .dma_en (dma_en), .dma_data (dma_data), .dma_ovf (dma_ovf),
    .gpio_dac_in (gpio_dac), .gpio_adc_in (gpio_adc), .adc_gpio_id (adc_gpio_id),
    .rp_clk (rp_clk), .rp_rstn (rp_rstn),
    .rp_s_tx_tdata (rp_s_tx_tdata), .rp_s_tx_tvalid (rp_s_tx_tvalid), .rp_s_tx_tready (rp_s_tx_tready),
    .rp_m_dac_tdata (rp_m_dac_tdata), .rp_m_dac_tvalid (rp_m_dac_tvalid), .rp_m_dac_tready (rp_m_dac_tready),
    .rp_tx_active (rp_tx_active),
    .rp_s_adc_tdata (rp_s_adc_tdata), .rp_s_adc_tvalid (rp_s_adc_tvalid), .rp_s_adc_tuser (rp_s_adc_tuser),
    .rp_m_rx_tdata (rp_m_rx_tdata), .rp_m_rx_tvalid (rp_m_rx_tvalid), .rp_m_rx_tready (rp_m_rx_tready),
    .rp_m_rx_room (rp_m_rx_room), .rp_rx_active (rp_rx_active),
    .rp_dac_cnt (rp_dac_cnt), .rp_tb_sync (rp_tb_sync),
    .rp_gpio_dac (rp_gpio_dac), .rp_gpio_adc (rp_gpio_adc), .rp_id (rp_id),
    .rp_s_axil_awaddr (rp_s_axil_awaddr), .rp_s_axil_awvalid (rp_s_axil_awvalid),
    .rp_s_axil_awready (rp_s_axil_awready), .rp_s_axil_wdata (rp_s_axil_wdata),
    .rp_s_axil_wstrb (rp_s_axil_wstrb), .rp_s_axil_wvalid (rp_s_axil_wvalid),
    .rp_s_axil_wready (rp_s_axil_wready), .rp_s_axil_bresp (rp_s_axil_bresp),
    .rp_s_axil_bvalid (rp_s_axil_bvalid), .rp_s_axil_bready (rp_s_axil_bready),
    .rp_s_axil_araddr (rp_s_axil_araddr), .rp_s_axil_arvalid (rp_s_axil_arvalid),
    .rp_s_axil_arready (rp_s_axil_arready), .rp_s_axil_rdata (rp_s_axil_rdata),
    .rp_s_axil_rresp (rp_s_axil_rresp), .rp_s_axil_rvalid (rp_s_axil_rvalid),
    .rp_s_axil_rready (rp_s_axil_rready),
    .rp_irq (rp_irq), .rp_ctrl_in (rp_ctrl_in),
    .rp_m_axi0_req (rp_m_axi0_awvalid | rp_m_axi0_wvalid | rp_m_axi0_arvalid),
    .rp_m_axi1_req (rp_m_axi1_awvalid | rp_m_axi1_wvalid | rp_m_axi1_arvalid));

  // optional (maia) socket inputs in shell v1: the sample clock and raw ADC samples are connected; the
  // generated clocks and the DDR masters are not (no clock generator, no HP1 path, no address guard yet)
  assign rp_samp_clk = slot_samp_clk;
  assign rp_samp_rstn = slot_samp_resetn;
  assign rp_adc_raw_data = adc_data;
  assign rp_adc_raw_valid = adc_valid;
  assign rp_aux_clk = 3'b000;
  assign rp_aux_rstn = 3'b000;
  assign rp_m_axi0_awready = 1'b0; assign rp_m_axi0_wready = 1'b0;
  assign rp_m_axi0_bid = 6'd0; assign rp_m_axi0_bresp = 2'd0; assign rp_m_axi0_bvalid = 1'b0;
  assign rp_m_axi0_arready = 1'b0; assign rp_m_axi0_rid = 6'd0; assign rp_m_axi0_rdata = 64'd0;
  assign rp_m_axi0_rresp = 2'd0; assign rp_m_axi0_rlast = 1'b0; assign rp_m_axi0_rvalid = 1'b0;
  assign rp_m_axi1_awready = 1'b0; assign rp_m_axi1_wready = 1'b0;
  assign rp_m_axi1_bid = 6'd0; assign rp_m_axi1_bresp = 2'd0; assign rp_m_axi1_bvalid = 1'b0;
  assign rp_m_axi1_arready = 1'b0; assign rp_m_axi1_rid = 6'd0; assign rp_m_axi1_rdata = 64'd0;
  assign rp_m_axi1_rresp = 2'd0; assign rp_m_axi1_rlast = 1'b0; assign rp_m_axi1_rvalid = 1'b0;

  // the reconfigurable partition (DFX: HD.RECONFIGURABLE, pblock in tezuka_slot/dfx_impl.tcl)
  slot_rm u_slot (
    .clk(rp_clk),
    .rstn(rp_rstn),
    .s_tx_tdata(rp_s_tx_tdata),
    .s_tx_tvalid(rp_s_tx_tvalid),
    .s_tx_tready(rp_s_tx_tready),
    .m_dac_tdata(rp_m_dac_tdata),
    .m_dac_tvalid(rp_m_dac_tvalid),
    .m_dac_tready(rp_m_dac_tready),
    .tx_active(rp_tx_active),
    .s_adc_tdata(rp_s_adc_tdata),
    .s_adc_tvalid(rp_s_adc_tvalid),
    .s_adc_tuser(rp_s_adc_tuser),
    .m_rx_tdata(rp_m_rx_tdata),
    .m_rx_tvalid(rp_m_rx_tvalid),
    .m_rx_tready(rp_m_rx_tready),
    .m_rx_room(rp_m_rx_room),
    .rx_active(rp_rx_active),
    .dac_cnt(rp_dac_cnt),
    .tb_sync(rp_tb_sync),
    .gpio_dac(rp_gpio_dac),
    .gpio_adc(rp_gpio_adc),
    .id(rp_id),
    .s_axil_awaddr(rp_s_axil_awaddr),
    .s_axil_awvalid(rp_s_axil_awvalid),
    .s_axil_awready(rp_s_axil_awready),
    .s_axil_wdata(rp_s_axil_wdata),
    .s_axil_wstrb(rp_s_axil_wstrb),
    .s_axil_wvalid(rp_s_axil_wvalid),
    .s_axil_wready(rp_s_axil_wready),
    .s_axil_bresp(rp_s_axil_bresp),
    .s_axil_bvalid(rp_s_axil_bvalid),
    .s_axil_bready(rp_s_axil_bready),
    .s_axil_araddr(rp_s_axil_araddr),
    .s_axil_arvalid(rp_s_axil_arvalid),
    .s_axil_arready(rp_s_axil_arready),
    .s_axil_rdata(rp_s_axil_rdata),
    .s_axil_rresp(rp_s_axil_rresp),
    .s_axil_rvalid(rp_s_axil_rvalid),
    .s_axil_rready(rp_s_axil_rready),
    .samp_clk(rp_samp_clk),
    .samp_rstn(rp_samp_rstn),
    .adc_raw_data(rp_adc_raw_data),
    .adc_raw_valid(rp_adc_raw_valid),
    .m_iq_data(rp_m_iq_data),
    .m_iq_valid(rp_m_iq_valid),
    .aux_clk(rp_aux_clk),
    .aux_rstn(rp_aux_rstn),
    .m_axi0_awid(rp_m_axi0_awid),
    .m_axi0_awaddr(rp_m_axi0_awaddr),
    .m_axi0_awlen(rp_m_axi0_awlen),
    .m_axi0_awsize(rp_m_axi0_awsize),
    .m_axi0_awburst(rp_m_axi0_awburst),
    .m_axi0_awlock(rp_m_axi0_awlock),
    .m_axi0_awcache(rp_m_axi0_awcache),
    .m_axi0_awprot(rp_m_axi0_awprot),
    .m_axi0_awqos(rp_m_axi0_awqos),
    .m_axi0_awvalid(rp_m_axi0_awvalid),
    .m_axi0_awready(rp_m_axi0_awready),
    .m_axi0_wid(rp_m_axi0_wid),
    .m_axi0_wdata(rp_m_axi0_wdata),
    .m_axi0_wstrb(rp_m_axi0_wstrb),
    .m_axi0_wlast(rp_m_axi0_wlast),
    .m_axi0_wvalid(rp_m_axi0_wvalid),
    .m_axi0_wready(rp_m_axi0_wready),
    .m_axi0_bid(rp_m_axi0_bid),
    .m_axi0_bresp(rp_m_axi0_bresp),
    .m_axi0_bvalid(rp_m_axi0_bvalid),
    .m_axi0_bready(rp_m_axi0_bready),
    .m_axi0_arid(rp_m_axi0_arid),
    .m_axi0_araddr(rp_m_axi0_araddr),
    .m_axi0_arlen(rp_m_axi0_arlen),
    .m_axi0_arsize(rp_m_axi0_arsize),
    .m_axi0_arburst(rp_m_axi0_arburst),
    .m_axi0_arlock(rp_m_axi0_arlock),
    .m_axi0_arcache(rp_m_axi0_arcache),
    .m_axi0_arprot(rp_m_axi0_arprot),
    .m_axi0_arqos(rp_m_axi0_arqos),
    .m_axi0_arvalid(rp_m_axi0_arvalid),
    .m_axi0_arready(rp_m_axi0_arready),
    .m_axi0_rid(rp_m_axi0_rid),
    .m_axi0_rdata(rp_m_axi0_rdata),
    .m_axi0_rresp(rp_m_axi0_rresp),
    .m_axi0_rlast(rp_m_axi0_rlast),
    .m_axi0_rvalid(rp_m_axi0_rvalid),
    .m_axi0_rready(rp_m_axi0_rready),
    .m_axi1_awid(rp_m_axi1_awid),
    .m_axi1_awaddr(rp_m_axi1_awaddr),
    .m_axi1_awlen(rp_m_axi1_awlen),
    .m_axi1_awsize(rp_m_axi1_awsize),
    .m_axi1_awburst(rp_m_axi1_awburst),
    .m_axi1_awlock(rp_m_axi1_awlock),
    .m_axi1_awcache(rp_m_axi1_awcache),
    .m_axi1_awprot(rp_m_axi1_awprot),
    .m_axi1_awqos(rp_m_axi1_awqos),
    .m_axi1_awvalid(rp_m_axi1_awvalid),
    .m_axi1_awready(rp_m_axi1_awready),
    .m_axi1_wid(rp_m_axi1_wid),
    .m_axi1_wdata(rp_m_axi1_wdata),
    .m_axi1_wstrb(rp_m_axi1_wstrb),
    .m_axi1_wlast(rp_m_axi1_wlast),
    .m_axi1_wvalid(rp_m_axi1_wvalid),
    .m_axi1_wready(rp_m_axi1_wready),
    .m_axi1_bid(rp_m_axi1_bid),
    .m_axi1_bresp(rp_m_axi1_bresp),
    .m_axi1_bvalid(rp_m_axi1_bvalid),
    .m_axi1_bready(rp_m_axi1_bready),
    .m_axi1_arid(rp_m_axi1_arid),
    .m_axi1_araddr(rp_m_axi1_araddr),
    .m_axi1_arlen(rp_m_axi1_arlen),
    .m_axi1_arsize(rp_m_axi1_arsize),
    .m_axi1_arburst(rp_m_axi1_arburst),
    .m_axi1_arlock(rp_m_axi1_arlock),
    .m_axi1_arcache(rp_m_axi1_arcache),
    .m_axi1_arprot(rp_m_axi1_arprot),
    .m_axi1_arqos(rp_m_axi1_arqos),
    .m_axi1_arvalid(rp_m_axi1_arvalid),
    .m_axi1_arready(rp_m_axi1_arready),
    .m_axi1_rid(rp_m_axi1_rid),
    .m_axi1_rdata(rp_m_axi1_rdata),
    .m_axi1_rresp(rp_m_axi1_rresp),
    .m_axi1_rlast(rp_m_axi1_rlast),
    .m_axi1_rvalid(rp_m_axi1_rvalid),
    .m_axi1_rready(rp_m_axi1_rready),
    .irq(rp_irq),
    .ctrl_in(rp_ctrl_in));

endmodule
