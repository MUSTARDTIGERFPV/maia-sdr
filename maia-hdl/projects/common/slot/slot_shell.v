// tezuka_slot: the static side of the module slot (socket interface v1).
//
// Everything between the stock blocks of the block design and the reconfigurable partition `slot_rm`:
//
//   TX   TX DMA (clk) -> [module, if it claims TX (tx_active)] -> TX crossing FIFO -> upack (samp_clk)
//        Bypass (slot empty, decoupled, in reset, forced, or tx_active = 0): the DMA goes straight to the FIFO.
//   RX   ADC FIFO (samp_clk) -> RX crossing FIFO -> s_adc (clk), with adc_cnt in tuser.
//        Module records (clk) -> 1024-beat record FIFO -> RX mux (samp_clk) -> RX DMA.
//        The RX mux takes the records while the module claims RX (rx_active), else the packed samples (cpack).
//   Timebase: adc_cnt and dac_cnt in samp_clk, zeroed together by the module's tb_sync.
//   Registers and the AXI-Lite guard: every access from the PS is accepted and answered here. Accesses to the
//   module go through when the slot is coupled and time out after TIMEOUT clk cycles; the answer for a cut or
//   timed-out access is OKAY with data 0 by default (SLVERR with CTRL bit 2).
//
// Register window 0x7C490000 (s0 with addr[16] = 1):
//   0x00 CTRL    [0] decouple  [1] slot reset  [2] error mode (1: SLVERR for cut accesses)
//                [3] force TX bypass  [4] force RX bypass. plmgrd writes 3, 1, 0 around a partial load.
//   0x04 MAGIC   0x534C4F54 ("SLOT")
//   0x08 DECCNT  accesses answered by the shell because the slot was decoupled or in reset
//   0x0C TOCNT   accesses to the module that timed out
//   0x10 ID      the module's id port (0 while decoupled)
//   0x14 VERSION [31:16] socket interface version (1), [15:0] shell version
//   0x18 STATUS  [0] TX path in the module  [1] RX path in the module  [2] module irq  [5:3] module ctrl_in
//                [6] decoupled or in reset  [8] m_axi0 request seen  [9] m_axi1 request seen (sticky, cleared by
//                a write of 1 to bit 8/9)
//   0x1C BUILD   shell build stamp (unix time of the static synthesis)
//   0x20/0x24    adc_cnt of the last sample handed to the module (low 32, high 16)
//   0x28/0x2C    dac_cnt as the module sees it (low 32, high 16)
// Module windows: s0 0x7C480000-0x7C48FFFF and s1 0x43C00000-0x43C3FFFF, forwarded with their full address.
// ADC register 0xB8 (up_adc_gpio_in) = the module ID while coupled and non-zero, else MAGIC.

`timescale 1ns/100ps

module slot_shell #(
  parameter        TIMEOUT = 1023,
  parameter [31:0] BUILD   = 32'h0,
  parameter [15:0] SHELL_VERSION = 16'h0001
) (
  input  wire        clk,
  input  wire        resetn,
  input  wire        samp_clk,
  input  wire        samp_resetn,

  // AXI-Lite from the PS: s0 = 0x7C480000/128 KB, s1 = 0x43C00000/256 KB
  input  wire [31:0] s0_awaddr,  input  wire s0_awvalid, output wire s0_awready,
  input  wire [31:0] s0_wdata,   input  wire [3:0] s0_wstrb, input wire s0_wvalid, output wire s0_wready,
  output wire [ 1:0] s0_bresp,   output wire s0_bvalid,  input  wire s0_bready,
  input  wire [31:0] s0_araddr,  input  wire s0_arvalid, output wire s0_arready,
  output wire [31:0] s0_rdata,   output wire [1:0] s0_rresp, output wire s0_rvalid, input wire s0_rready,
  input  wire [31:0] s1_awaddr,  input  wire s1_awvalid, output wire s1_awready,
  input  wire [31:0] s1_wdata,   input  wire [3:0] s1_wstrb, input wire s1_wvalid, output wire s1_wready,
  output wire [ 1:0] s1_bresp,   output wire s1_bvalid,  input  wire s1_bready,
  input  wire [31:0] s1_araddr,  input  wire s1_arvalid, output wire s1_arready,
  output wire [31:0] s1_rdata,   output wire [1:0] s1_rresp, output wire s1_rvalid, input wire s1_rready,

  // TX DMA (clk) and the upack input (samp_clk)
  input  wire [63:0] txdma_tdata, input wire txdma_tvalid, output wire txdma_tready,
  output wire [63:0] upack_data,  output wire upack_valid, input wire upack_ready,
  input  wire        upack_rd_en,                   // one DAC-path sample taken (samp_clk)

  // ADC FIFO output, cpack output and the RX DMA write port (samp_clk)
  input  wire [63:0] adc_data,    input  wire adc_valid,
  input  wire        cp_en,       input  wire [63:0] cp_data, output wire cp_ovf,
  output wire        dma_en,      output wire [63:0] dma_data, input wire dma_ovf,

  // axi_ad9361 GPIO (clk = the core's up_clk)
  input  wire [31:0] gpio_dac_in, input  wire [31:0] gpio_adc_in,
  output reg  [31:0] adc_gpio_id,

  // ---------------------------------------------------------------- the partition (names as the module sees them)
  output wire        rp_clk,
  output reg         rp_rstn,
  output wire [63:0] rp_s_tx_tdata, output wire rp_s_tx_tvalid, input wire rp_s_tx_tready,
  input  wire [63:0] rp_m_dac_tdata, input wire rp_m_dac_tvalid, output wire rp_m_dac_tready,
  input  wire        rp_tx_active,
  output wire [63:0] rp_s_adc_tdata, output wire rp_s_adc_tvalid, output wire [47:0] rp_s_adc_tuser,
  input  wire [63:0] rp_m_rx_tdata, input wire rp_m_rx_tvalid, output wire rp_m_rx_tready,
  output reg  [15:0] rp_m_rx_room,
  input  wire        rp_rx_active,
  output reg  [47:0] rp_dac_cnt,
  input  wire        rp_tb_sync,
  output reg  [31:0] rp_gpio_dac, output reg [31:0] rp_gpio_adc,
  input  wire [31:0] rp_id,
  output reg  [31:0] rp_s_axil_awaddr, output reg rp_s_axil_awvalid, input wire rp_s_axil_awready,
  output reg  [31:0] rp_s_axil_wdata, output reg [3:0] rp_s_axil_wstrb, output reg rp_s_axil_wvalid,
  input  wire        rp_s_axil_wready,
  input  wire [ 1:0] rp_s_axil_bresp, input wire rp_s_axil_bvalid, output reg rp_s_axil_bready,
  output reg  [31:0] rp_s_axil_araddr, output reg rp_s_axil_arvalid, input wire rp_s_axil_arready,
  input  wire [31:0] rp_s_axil_rdata, input wire [1:0] rp_s_axil_rresp, input wire rp_s_axil_rvalid,
  output reg         rp_s_axil_rready,
  // optional ports the shell only observes in v1
  input  wire        rp_irq,
  input  wire [ 2:0] rp_ctrl_in,
  input  wire        rp_m_axi0_req,
  input  wire        rp_m_axi1_req
);

  localparam [31:0] MAGIC = 32'h534C4F54;

  // ================================================================ control and the AXI-Lite guard
  localparam S_IDLE = 3'd0, S_RDEC = 3'd1, S_RRP = 3'd2, S_RRESP = 3'd3,
             S_WDEC = 3'd4, S_WRP = 3'd5, S_WRESP = 3'd6;

  reg  [ 2:0] state;
  reg         port;          // which slave port the current access came in on
  reg  [31:0] addr;          // full PS address of the current access
  reg         is_reg;        // shell register window
  reg  [31:0] wdata;
  reg  [ 3:0] wstrb;
  reg  [ 4:0] ctrl;
  reg  [31:0] dec_cnt, to_cnt;
  reg  [15:0] timer;
  reg  [ 1:0] axi_seen;

  reg         awready_r, wready_r, bvalid_r, arready_r, rvalid_r;
  reg  [ 1:0] bresp_r, rresp_r;
  reg  [31:0] rdata_r;

  assign s0_awready = awready_r & ~port;  assign s1_awready = awready_r & port;
  assign s0_wready  = wready_r  & ~port;  assign s1_wready  = wready_r  & port;
  assign s0_bvalid  = bvalid_r  & ~port;  assign s1_bvalid  = bvalid_r  & port;
  assign s0_arready = arready_r & ~port;  assign s1_arready = arready_r & port;
  assign s0_rvalid  = rvalid_r  & ~port;  assign s1_rvalid  = rvalid_r  & port;
  assign s0_bresp = bresp_r;  assign s1_bresp = bresp_r;
  assign s0_rresp = rresp_r;  assign s1_rresp = rresp_r;
  assign s0_rdata = rdata_r;  assign s1_rdata = rdata_r;
  wire bready_sel = port ? s1_bready : s0_bready;
  wire rready_sel = port ? s1_rready : s0_rready;

  // the module windows, as full addresses (the interconnect may or may not strip the base)
  wire [31:0] a0r = {16'h7C48, s0_araddr[15:0]}, a0w = {16'h7C48, s0_awaddr[15:0]};
  wire [31:0] a1r = {14'h10F0, s1_araddr[17:0]}, a1w = {14'h10F0, s1_awaddr[17:0]};

  wire        decoupled = ctrl[0] | ctrl[1];
  wire [ 1:0] cut_resp  = ctrl[2] ? 2'b10 : 2'b00;

  reg  [31:0] id_live;
  reg         tx_sel, rx_sel;
  reg  [47:0] adc_cnt_seen;
  reg  [47:0] dac_cnt_clk;

  reg  [31:0] reg_rdata;
  always @(*) begin
    case (addr[5:2])
      4'd0:  reg_rdata = {27'd0, ctrl};
      4'd1:  reg_rdata = MAGIC;
      4'd2:  reg_rdata = dec_cnt;
      4'd3:  reg_rdata = to_cnt;
      4'd4:  reg_rdata = id_live;
      4'd5:  reg_rdata = {16'd1, SHELL_VERSION};
      4'd6:  reg_rdata = {22'd0, axi_seen, 1'b0, decoupled, rp_ctrl_in & {3{~decoupled}},
                          rp_irq & ~decoupled, rx_sel, tx_sel};
      4'd7:  reg_rdata = BUILD;
      4'd8:  reg_rdata = adc_cnt_seen[31:0];
      4'd9:  reg_rdata = {16'd0, adc_cnt_seen[47:32]};
      4'd10: reg_rdata = dac_cnt_clk[31:0];
      4'd11: reg_rdata = {16'd0, dac_cnt_clk[47:32]};
      default: reg_rdata = 32'd0;
    endcase
  end

  always @(posedge clk) begin
    if (!resetn) begin
      state <= S_IDLE; port <= 1'b0; addr <= 32'd0; is_reg <= 1'b0; wdata <= 32'd0; wstrb <= 4'd0;
      awready_r <= 1'b0; wready_r <= 1'b0; bvalid_r <= 1'b0; bresp_r <= 2'b00;
      arready_r <= 1'b0; rvalid_r <= 1'b0; rresp_r <= 2'b00; rdata_r <= 32'd0;
      rp_s_axil_awvalid <= 1'b0; rp_s_axil_wvalid <= 1'b0; rp_s_axil_bready <= 1'b0;
      rp_s_axil_arvalid <= 1'b0; rp_s_axil_rready <= 1'b0;
      rp_s_axil_awaddr <= 32'd0; rp_s_axil_araddr <= 32'd0; rp_s_axil_wdata <= 32'd0; rp_s_axil_wstrb <= 4'd0;
      ctrl <= 5'd0; dec_cnt <= 32'd0; to_cnt <= 32'd0; timer <= 16'd0; axi_seen <= 2'b00;
      rp_rstn <= 1'b0;
    end else begin
      rp_rstn <= ~ctrl[1];
      if (!decoupled) axi_seen <= axi_seen | {rp_m_axi1_req, rp_m_axi0_req};
      awready_r <= 1'b0;
      wready_r <= 1'b0;
      arready_r <= 1'b0;
      case (state)
        S_IDLE: begin
          if (s0_arvalid) begin
            port <= 1'b0; arready_r <= 1'b1; addr <= a0r; is_reg <= s0_araddr[16]; state <= S_RDEC;
          end else if (s1_arvalid) begin
            port <= 1'b1; arready_r <= 1'b1; addr <= a1r; is_reg <= 1'b0; state <= S_RDEC;
          end else if (s0_awvalid && s0_wvalid) begin
            port <= 1'b0; awready_r <= 1'b1; wready_r <= 1'b1; addr <= a0w; is_reg <= s0_awaddr[16];
            wdata <= s0_wdata; wstrb <= s0_wstrb; state <= S_WDEC;
          end else if (s1_awvalid && s1_wvalid) begin
            port <= 1'b1; awready_r <= 1'b1; wready_r <= 1'b1; addr <= a1w; is_reg <= 1'b0;
            wdata <= s1_wdata; wstrb <= s1_wstrb; state <= S_WDEC;
          end
        end

        S_RDEC: begin
          if (is_reg) begin
            rdata_r <= reg_rdata; rresp_r <= 2'b00; rvalid_r <= 1'b1; state <= S_RRESP;
          end else if (decoupled) begin
            rdata_r <= 32'd0; rresp_r <= cut_resp; rvalid_r <= 1'b1;
            dec_cnt <= dec_cnt + 1'b1; state <= S_RRESP;
          end else begin
            rp_s_axil_araddr <= addr; rp_s_axil_arvalid <= 1'b1; rp_s_axil_rready <= 1'b1;
            timer <= 16'd0; state <= S_RRP;
          end
        end

        S_RRP: begin
          timer <= timer + 1'b1;
          if (rp_s_axil_arvalid && rp_s_axil_arready) rp_s_axil_arvalid <= 1'b0;
          if (rp_s_axil_rvalid && rp_s_axil_rready && !decoupled) begin
            rp_s_axil_arvalid <= 1'b0; rp_s_axil_rready <= 1'b0;
            rdata_r <= rp_s_axil_rdata; rresp_r <= rp_s_axil_rresp; rvalid_r <= 1'b1; state <= S_RRESP;
          end else if (timer == TIMEOUT || decoupled) begin
            rp_s_axil_arvalid <= 1'b0; rp_s_axil_rready <= 1'b0;
            rdata_r <= 32'd0; rresp_r <= cut_resp; rvalid_r <= 1'b1;
            to_cnt <= to_cnt + 1'b1; state <= S_RRESP;
          end
        end

        S_RRESP: begin
          if (rready_sel) begin rvalid_r <= 1'b0; state <= S_IDLE; end
        end

        S_WDEC: begin
          if (is_reg) begin
            if (addr[5:2] == 4'd0 && wstrb[0]) ctrl <= wdata[4:0];
            if (addr[5:2] == 4'd6 && wstrb[1]) axi_seen <= axi_seen & ~wdata[9:8];
            bresp_r <= 2'b00; bvalid_r <= 1'b1; state <= S_WRESP;
          end else if (decoupled) begin
            bresp_r <= cut_resp; bvalid_r <= 1'b1; dec_cnt <= dec_cnt + 1'b1; state <= S_WRESP;
          end else begin
            rp_s_axil_awaddr <= addr; rp_s_axil_awvalid <= 1'b1;
            rp_s_axil_wdata <= wdata; rp_s_axil_wstrb <= wstrb; rp_s_axil_wvalid <= 1'b1;
            rp_s_axil_bready <= 1'b1; timer <= 16'd0; state <= S_WRP;
          end
        end

        S_WRP: begin
          timer <= timer + 1'b1;
          if (rp_s_axil_awvalid && rp_s_axil_awready) rp_s_axil_awvalid <= 1'b0;
          if (rp_s_axil_wvalid && rp_s_axil_wready) rp_s_axil_wvalid <= 1'b0;
          if (rp_s_axil_bvalid && rp_s_axil_bready && !decoupled) begin
            rp_s_axil_awvalid <= 1'b0; rp_s_axil_wvalid <= 1'b0; rp_s_axil_bready <= 1'b0;
            bresp_r <= rp_s_axil_bresp; bvalid_r <= 1'b1; state <= S_WRESP;
          end else if (timer == TIMEOUT || decoupled) begin
            rp_s_axil_awvalid <= 1'b0; rp_s_axil_wvalid <= 1'b0; rp_s_axil_bready <= 1'b0;
            bresp_r <= cut_resp; bvalid_r <= 1'b1; to_cnt <= to_cnt + 1'b1; state <= S_WRESP;
          end
        end

        S_WRESP: begin
          if (bready_sel) begin bvalid_r <= 1'b0; state <= S_IDLE; end
        end

        default: state <= S_IDLE;
      endcase
    end
  end

  // ================================================================ coupling: what the shell takes from the module
  always @(posedge clk) begin
    if (!resetn) begin
      tx_sel <= 1'b0; rx_sel <= 1'b0; id_live <= 32'd0; adc_gpio_id <= MAGIC;
      rp_gpio_dac <= 32'd0; rp_gpio_adc <= 32'd0;
    end else begin
      tx_sel <= ~decoupled & ~ctrl[3] & rp_tx_active;
      rx_sel <= ~decoupled & ~ctrl[4] & rp_rx_active;
      id_live <= decoupled ? 32'd0 : rp_id;
      adc_gpio_id <= (decoupled || id_live == 32'd0) ? MAGIC : id_live;
      rp_gpio_dac <= gpio_dac_in;
      rp_gpio_adc <= gpio_adc_in;
    end
  end
  assign rp_clk = clk;

  // ================================================================ TX: DMA -> (module) -> crossing FIFO -> upack
  wire        txf_tready;
  assign rp_s_tx_tdata   = txdma_tdata;
  assign rp_s_tx_tvalid  = txdma_tvalid & tx_sel;
  assign txdma_tready    = tx_sel ? rp_s_tx_tready : txf_tready;
  assign rp_m_dac_tready = tx_sel & txf_tready;
  wire [63:0] txf_tdata  = tx_sel ? rp_m_dac_tdata  : txdma_tdata;
  wire        txf_tvalid = tx_sel ? rp_m_dac_tvalid : txdma_tvalid;

  xpm_fifo_axis #(
    .CDC_SYNC_STAGES(3), .CLOCKING_MODE("independent_clock"), .FIFO_DEPTH(16),
    .FIFO_MEMORY_TYPE("distributed"), .PACKET_FIFO("false"), .TDATA_WIDTH(64), .TUSER_WIDTH(1),
    .TID_WIDTH(1), .TDEST_WIDTH(1), .USE_ADV_FEATURES("0000"), .RELATED_CLOCKS(0)
  ) u_tx_fifo (
    .s_aclk(clk), .s_aresetn(resetn), .m_aclk(samp_clk),
    .s_axis_tdata(txf_tdata), .s_axis_tvalid(txf_tvalid), .s_axis_tready(txf_tready),
    .s_axis_tlast(1'b0), .s_axis_tuser(1'b0), .s_axis_tid(1'b0), .s_axis_tdest(1'b0),
    .s_axis_tkeep(8'hFF), .s_axis_tstrb(8'hFF),
    .m_axis_tdata(upack_data), .m_axis_tvalid(upack_valid), .m_axis_tready(upack_ready),
    .m_axis_tlast(), .m_axis_tuser(), .m_axis_tid(), .m_axis_tdest(), .m_axis_tkeep(), .m_axis_tstrb(),
    .injectdbiterr_axis(1'b0), .injectsbiterr_axis(1'b0),
    .almost_empty_axis(), .almost_full_axis(), .dbiterr_axis(), .sbiterr_axis(),
    .prog_empty_axis(), .prog_full_axis(), .rd_data_count_axis(), .wr_data_count_axis());

  // ================================================================ timebase (samp_clk)
  wire tb_pulse_s;
  xpm_cdc_pulse #(.DEST_SYNC_FF(3), .REG_OUTPUT(1), .RST_USED(0)) u_tb_sync (
    .src_clk(clk), .src_pulse(rp_tb_sync & ~decoupled & resetn), .src_rst(1'b0),
    .dest_clk(samp_clk), .dest_pulse(tb_pulse_s), .dest_rst(1'b0));

  reg [47:0] adc_cnt, dac_cnt;
  always @(posedge samp_clk) begin
    if (!samp_resetn || tb_pulse_s) begin
      adc_cnt <= 48'd0;
      dac_cnt <= 48'd0;
    end else begin
      if (adc_valid) adc_cnt <= adc_cnt + 1'b1;
      if (upack_rd_en) dac_cnt <= dac_cnt + 1'b1;
    end
  end

  // dac_cnt to clk: a coherent snapshot, refreshed every few cycles
  reg         hs_send;
  reg  [47:0] hs_data;
  wire        hs_rcv, hs_req;
  wire [47:0] hs_out;
  always @(posedge samp_clk) begin
    if (!samp_resetn) begin
      hs_send <= 1'b0; hs_data <= 48'd0;
    end else if (!hs_send && !hs_rcv) begin
      hs_data <= dac_cnt; hs_send <= 1'b1;
    end else if (hs_send && hs_rcv) begin
      hs_send <= 1'b0;
    end
  end
  xpm_cdc_handshake #(.DEST_EXT_HSK(0), .DEST_SYNC_FF(3), .SRC_SYNC_FF(3), .WIDTH(48)) u_dac_cnt (
    .src_clk(samp_clk), .src_in(hs_data), .src_send(hs_send), .src_rcv(hs_rcv),
    .dest_clk(clk), .dest_req(hs_req), .dest_ack(1'b0), .dest_out(hs_out));
  always @(posedge clk) begin
    if (hs_req) dac_cnt_clk <= hs_out;
    rp_dac_cnt <= dac_cnt_clk;
  end

  // ================================================================ RX in: ADC samples to the module (samp_clk -> clk)
  wire [63:0] rxi_tdata;
  wire [47:0] rxi_tuser;
  wire        rxi_tvalid;
  xpm_fifo_axis #(
    .CDC_SYNC_STAGES(3), .CLOCKING_MODE("independent_clock"), .FIFO_DEPTH(16),
    .FIFO_MEMORY_TYPE("distributed"), .PACKET_FIFO("false"), .TDATA_WIDTH(64), .TUSER_WIDTH(48),
    .TID_WIDTH(1), .TDEST_WIDTH(1), .USE_ADV_FEATURES("0000"), .RELATED_CLOCKS(0)
  ) u_rx_in_fifo (
    .s_aclk(samp_clk), .s_aresetn(samp_resetn), .m_aclk(clk),
    .s_axis_tdata(adc_data), .s_axis_tvalid(adc_valid), .s_axis_tready(),
    .s_axis_tlast(1'b0), .s_axis_tuser(adc_cnt), .s_axis_tid(1'b0), .s_axis_tdest(1'b0),
    .s_axis_tkeep(8'hFF), .s_axis_tstrb(8'hFF),
    .m_axis_tdata(rxi_tdata), .m_axis_tvalid(rxi_tvalid), .m_axis_tready(1'b1),
    .m_axis_tlast(), .m_axis_tuser(rxi_tuser), .m_axis_tid(), .m_axis_tdest(), .m_axis_tkeep(),
    .m_axis_tstrb(),
    .injectdbiterr_axis(1'b0), .injectsbiterr_axis(1'b0),
    .almost_empty_axis(), .almost_full_axis(), .dbiterr_axis(), .sbiterr_axis(),
    .prog_empty_axis(), .prog_full_axis(), .rd_data_count_axis(), .wr_data_count_axis());

  reg [63:0] s_adc_tdata_r;
  reg [47:0] s_adc_tuser_r;
  reg        s_adc_tvalid_r;
  always @(posedge clk) begin
    s_adc_tdata_r  <= rxi_tdata;
    s_adc_tuser_r  <= rxi_tuser;
    s_adc_tvalid_r <= rxi_tvalid & resetn;
    if (rxi_tvalid) adc_cnt_seen <= rxi_tuser;
  end
  assign rp_s_adc_tdata  = s_adc_tdata_r;
  assign rp_s_adc_tuser  = s_adc_tuser_r;
  assign rp_s_adc_tvalid = s_adc_tvalid_r;

  // ================================================================ RX out: module records (clk -> samp_clk)
  wire [10:0] rec_count;
  wire [63:0] rec_tdata;
  wire        rec_tvalid, rec_s_tready;
  xpm_fifo_axis #(
    .CDC_SYNC_STAGES(3), .CLOCKING_MODE("independent_clock"), .FIFO_DEPTH(1024),
    .FIFO_MEMORY_TYPE("block"), .PACKET_FIFO("false"), .TDATA_WIDTH(64), .TUSER_WIDTH(1),
    .TID_WIDTH(1), .TDEST_WIDTH(1), .USE_ADV_FEATURES("0004"), .WR_DATA_COUNT_WIDTH(11),
    .RELATED_CLOCKS(0)
  ) u_rec_fifo (
    .s_aclk(clk), .s_aresetn(resetn), .m_aclk(samp_clk),
    .s_axis_tdata(rp_m_rx_tdata), .s_axis_tvalid(rp_m_rx_tvalid & ~decoupled), .s_axis_tready(rec_s_tready),
    .s_axis_tlast(1'b0), .s_axis_tuser(1'b0), .s_axis_tid(1'b0), .s_axis_tdest(1'b0),
    .s_axis_tkeep(8'hFF), .s_axis_tstrb(8'hFF),
    .m_axis_tdata(rec_tdata), .m_axis_tvalid(rec_tvalid), .m_axis_tready(1'b1),
    .m_axis_tlast(), .m_axis_tuser(), .m_axis_tid(), .m_axis_tdest(), .m_axis_tkeep(), .m_axis_tstrb(),
    .injectdbiterr_axis(1'b0), .injectsbiterr_axis(1'b0),
    .almost_empty_axis(), .almost_full_axis(), .dbiterr_axis(), .sbiterr_axis(),
    .prog_empty_axis(), .prog_full_axis(), .rd_data_count_axis(), .wr_data_count_axis(rec_count));
  assign rp_m_rx_tready = rec_s_tready;

  always @(posedge clk)
    rp_m_rx_room <= (rec_count >= 11'd1023) ? 16'd0 : 16'd1023 - {5'd0, rec_count};

  // RX mux in front of the DMA (what lte_rx_mux / docsis_rx_mux were); the record FIFO is always drained
  wire rx_sel_s;
  xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(0)) u_rx_sel (
    .src_clk(clk), .src_in(rx_sel), .dest_clk(samp_clk), .dest_out(rx_sel_s));
  assign dma_en   = rx_sel_s ? rec_tvalid : cp_en;
  assign dma_data = rx_sel_s ? rec_tdata  : cp_data;
  assign cp_ovf   = rx_sel_s ? 1'b0       : dma_ovf;

endmodule
