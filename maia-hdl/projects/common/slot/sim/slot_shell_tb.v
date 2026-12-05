// tezuka_slot: testbench for slot_shell with a module in the partition (rm_blank.v or rm_docsis.v).
// Checks the guard (registers, timeouts, decouple), the TX and RX bypass and module paths, and the ID.
`timescale 1ns/100ps
module slot_shell_tb;
  reg clk = 0, samp_clk = 0, resetn = 0, samp_resetn = 0;
  always #5 clk = ~clk;
  always #16.276 samp_clk = ~samp_clk;   // 30.72 MHz

  reg  [31:0] s0_awaddr = 0, s0_wdata = 0, s0_araddr = 0; reg [3:0] s0_wstrb = 0;
  reg s0_awvalid = 0, s0_wvalid = 0, s0_bready = 0, s0_arvalid = 0, s0_rready = 0;
  wire s0_awready, s0_wready, s0_bvalid, s0_arready, s0_rvalid; wire [1:0] s0_bresp, s0_rresp; wire [31:0] s0_rdata;
  reg  [31:0] s1_awaddr = 0, s1_wdata = 0, s1_araddr = 0; reg [3:0] s1_wstrb = 0;
  reg s1_awvalid = 0, s1_wvalid = 0, s1_bready = 0, s1_arvalid = 0, s1_rready = 0;
  wire s1_awready, s1_wready, s1_bvalid, s1_arready, s1_rvalid; wire [1:0] s1_bresp, s1_rresp; wire [31:0] s1_rdata;

  reg [63:0] txdma_tdata = 0; reg txdma_tvalid = 0; wire txdma_tready;
  wire [63:0] upack_data; wire upack_valid; reg upack_ready = 1;
  reg [63:0] adc_data = 0; reg adc_valid = 0;
  reg cp_en = 0; reg [63:0] cp_data = 0; wire cp_ovf; wire dma_en; wire [63:0] dma_data; reg dma_ovf = 0;
  reg [31:0] gpio_dac = 0, gpio_adc = 0; wire [31:0] adc_gpio_id;

`define RP_WIRES
`include "slot_tb_rpwires.vh"

  slot_shell #(.TIMEOUT(63), .BUILD(32'h12345678)) dut (
    .clk(clk), .resetn(resetn), .samp_clk(samp_clk), .samp_resetn(samp_resetn),
    .s0_awaddr(s0_awaddr), .s0_awvalid(s0_awvalid), .s0_awready(s0_awready), .s0_wdata(s0_wdata),
    .s0_wstrb(s0_wstrb), .s0_wvalid(s0_wvalid), .s0_wready(s0_wready), .s0_bresp(s0_bresp),
    .s0_bvalid(s0_bvalid), .s0_bready(s0_bready), .s0_araddr(s0_araddr), .s0_arvalid(s0_arvalid),
    .s0_arready(s0_arready), .s0_rdata(s0_rdata), .s0_rresp(s0_rresp), .s0_rvalid(s0_rvalid), .s0_rready(s0_rready),
    .s1_awaddr(s1_awaddr), .s1_awvalid(s1_awvalid), .s1_awready(s1_awready), .s1_wdata(s1_wdata),
    .s1_wstrb(s1_wstrb), .s1_wvalid(s1_wvalid), .s1_wready(s1_wready), .s1_bresp(s1_bresp),
    .s1_bvalid(s1_bvalid), .s1_bready(s1_bready), .s1_araddr(s1_araddr), .s1_arvalid(s1_arvalid),
    .s1_arready(s1_arready), .s1_rdata(s1_rdata), .s1_rresp(s1_rresp), .s1_rvalid(s1_rvalid), .s1_rready(s1_rready),
    .txdma_tdata(txdma_tdata), .txdma_tvalid(txdma_tvalid), .txdma_tready(txdma_tready),
    .upack_data(upack_data), .upack_valid(upack_valid), .upack_ready(upack_ready), .upack_rd_en(upack_valid & upack_ready),
    .adc_data(adc_data), .adc_valid(adc_valid),
    .cp_en(cp_en), .cp_data(cp_data), .cp_ovf(cp_ovf), .dma_en(dma_en), .dma_data(dma_data), .dma_ovf(dma_ovf),
    .gpio_dac_in(gpio_dac), .gpio_adc_in(gpio_adc), .adc_gpio_id(adc_gpio_id),
    .rp_clk(rp_clk), .rp_rstn(rp_rstn),
    .rp_s_tx_tdata(rp_s_tx_tdata), .rp_s_tx_tvalid(rp_s_tx_tvalid), .rp_s_tx_tready(rp_s_tx_tready),
    .rp_m_dac_tdata(rp_m_dac_tdata), .rp_m_dac_tvalid(rp_m_dac_tvalid), .rp_m_dac_tready(rp_m_dac_tready),
    .rp_tx_active(rp_tx_active),
    .rp_s_adc_tdata(rp_s_adc_tdata), .rp_s_adc_tvalid(rp_s_adc_tvalid), .rp_s_adc_tuser(rp_s_adc_tuser),
    .rp_m_rx_tdata(rp_m_rx_tdata), .rp_m_rx_tvalid(rp_m_rx_tvalid), .rp_m_rx_tready(rp_m_rx_tready),
    .rp_m_rx_room(rp_m_rx_room), .rp_rx_active(rp_rx_active), .rp_dac_cnt(rp_dac_cnt), .rp_tb_sync(rp_tb_sync),
    .rp_gpio_dac(rp_gpio_dac), .rp_gpio_adc(rp_gpio_adc), .rp_id(rp_id),
    .rp_s_axil_awaddr(rp_s_axil_awaddr), .rp_s_axil_awvalid(rp_s_axil_awvalid), .rp_s_axil_awready(rp_s_axil_awready),
    .rp_s_axil_wdata(rp_s_axil_wdata), .rp_s_axil_wstrb(rp_s_axil_wstrb), .rp_s_axil_wvalid(rp_s_axil_wvalid),
    .rp_s_axil_wready(rp_s_axil_wready), .rp_s_axil_bresp(rp_s_axil_bresp), .rp_s_axil_bvalid(rp_s_axil_bvalid),
    .rp_s_axil_bready(rp_s_axil_bready), .rp_s_axil_araddr(rp_s_axil_araddr), .rp_s_axil_arvalid(rp_s_axil_arvalid),
    .rp_s_axil_arready(rp_s_axil_arready), .rp_s_axil_rdata(rp_s_axil_rdata), .rp_s_axil_rresp(rp_s_axil_rresp),
    .rp_s_axil_rvalid(rp_s_axil_rvalid), .rp_s_axil_rready(rp_s_axil_rready),
    .rp_irq(rp_irq), .rp_ctrl_in(rp_ctrl_in), .rp_m_axi0_req(rp_m_axi0_awvalid), .rp_m_axi1_req(rp_m_axi1_awvalid));

  assign rp_samp_clk = samp_clk; assign rp_samp_rstn = samp_resetn;
  assign rp_adc_raw_data = adc_data; assign rp_adc_raw_valid = adc_valid;
  assign rp_aux_clk = 0; assign rp_aux_rstn = 0;
  assign rp_m_axi0_awready = 0; assign rp_m_axi0_wready = 0; assign rp_m_axi0_bid = 0; assign rp_m_axi0_bresp = 0;
  assign rp_m_axi0_bvalid = 0; assign rp_m_axi0_arready = 0; assign rp_m_axi0_rid = 0; assign rp_m_axi0_rdata = 0;
  assign rp_m_axi0_rresp = 0; assign rp_m_axi0_rlast = 0; assign rp_m_axi0_rvalid = 0;
  assign rp_m_axi1_awready = 0; assign rp_m_axi1_wready = 0; assign rp_m_axi1_bid = 0; assign rp_m_axi1_bresp = 0;
  assign rp_m_axi1_bvalid = 0; assign rp_m_axi1_arready = 0; assign rp_m_axi1_rid = 0; assign rp_m_axi1_rdata = 0;
  assign rp_m_axi1_rresp = 0; assign rp_m_axi1_rlast = 0; assign rp_m_axi1_rvalid = 0;

`include "slot_tb_rpinst.vh"

  integer errors = 0;
  task check(input [255:0] what, input [31:0] got, input [31:0] exp);
    begin
      if (got !== exp) begin errors = errors + 1; $display("FAIL %0s: got %08x expected %08x", what, got, exp); end
      else $display("ok   %0s: %08x", what, got);
    end
  endtask

  task rd0(input [31:0] a, output [31:0] d, output [1:0] r);
    begin
      @(posedge clk); s0_araddr <= a; s0_arvalid <= 1; s0_rready <= 1;
      @(posedge clk); while (!s0_arready) @(posedge clk); s0_arvalid <= 0;
      while (!s0_rvalid) @(posedge clk); d = s0_rdata; r = s0_rresp; @(posedge clk); s0_rready <= 0;
    end
  endtask
  task wr0(input [31:0] a, input [31:0] d);
    begin
      @(posedge clk); s0_awaddr <= a; s0_wdata <= d; s0_wstrb <= 4'hF; s0_awvalid <= 1; s0_wvalid <= 1; s0_bready <= 1;
      @(posedge clk); while (!s0_awready) @(posedge clk); s0_awvalid <= 0; s0_wvalid <= 0;
      while (!s0_bvalid) @(posedge clk); @(posedge clk); s0_bready <= 0;
    end
  endtask
  task rd1(input [31:0] a, output [31:0] d, output [1:0] r);
    begin
      @(posedge clk); s1_araddr <= a; s1_arvalid <= 1; s1_rready <= 1;
      @(posedge clk); while (!s1_arready) @(posedge clk); s1_arvalid <= 0;
      while (!s1_rvalid) @(posedge clk); d = s1_rdata; r = s1_rresp; @(posedge clk); s1_rready <= 0;
    end
  endtask

  // ADC samples at the sample rate; cpack beats every 2 samples
  reg [15:0] smp = 0;
  always @(posedge samp_clk) if (samp_resetn) begin
    adc_valid <= 1; smp <= smp + 1; adc_data <= {smp + 16'd3, smp + 16'd2, smp + 16'd1, smp};
    cp_en <= smp[0]; cp_data <= {48'hC0FFEE000000, smp};
  end

  // count what reaches the DMA and the DAC
  integer n_dma = 0, n_dma_cp = 0, n_dac = 0; reg [63:0] last_dac = 0, last_dma = 0;
  always @(posedge samp_clk) begin
    if (dma_en) begin n_dma = n_dma + 1; last_dma <= dma_data; if (dma_data[63:40] == 24'hC0FFEE) n_dma_cp = n_dma_cp + 1; end
    if (upack_valid && upack_ready) begin n_dac = n_dac + 1; last_dac <= upack_data; end
  end

  reg [31:0] d; reg [1:0] r; integer i;
  initial begin
    repeat (20) @(posedge clk); resetn <= 1; samp_resetn <= 1;
    repeat (20) @(posedge clk);
    rd0(32'h7C490004, d, r); check("MAGIC", d, 32'h534C4F54);
    rd0(32'h7C490014, d, r); check("VERSION", d, 32'h00010001);
    rd0(32'h7C49001C, d, r); check("BUILD", d, 32'h12345678);
    rd0(32'h7C480004, d, r); check("module ID read", d, `EXP_ID); check("module ID resp", r, 0);
    rd0(32'h7C48FFF0, d, r); check("module far read", d, 0);
    rd1(32'h43C10000, d, r); check("dvb window read", d, 0); check("dvb window resp", r, 0);
    rd0(32'h7C49000C, d, r); check("TOCNT", d, `EXP_TO);
    rd0(32'h7C490010, d, r); check("ID reg", d, `EXP_IDREG);
    check("0xB8", adc_gpio_id, `EXP_B8);
    // decouple: module reads cut, counted
    wr0(32'h7C490000, 3);
    rd0(32'h7C480004, d, r); check("decoupled read", d, 0); check("decoupled resp", r, 0);
    rd0(32'h7C490008, d, r); check("DECCNT", d, 1);
    check("0xB8 decoupled", adc_gpio_id, 32'h534C4F54);
    wr0(32'h7C490000, 7);
    rd0(32'h7C480004, d, r); check("decoupled read, error mode", r, 2);
    wr0(32'h7C490000, 1); wr0(32'h7C490000, 0);
    repeat (10) @(posedge clk);
    // TX: 100 beats from the DMA; with bit 11 clear everything bypasses
    gpio_dac <= 0;
    for (i = 0; i < 100; i = i + 1) begin
      @(posedge clk); txdma_tdata <= {32'hAB000000 | i, 32'h12340000 | i}; txdma_tvalid <= 1;
      @(posedge clk); while (!txdma_tready) @(posedge clk); txdma_tvalid <= 0;
    end
    repeat (200) @(posedge clk);
    check("TX bypass beats", n_dac, 100); check("TX bypass last", last_dac[31:0], 32'h12340063);
    check("RX bypass cpack beats", n_dma, n_dma_cp);
    rd0(32'h7C490018, d, r); check("STATUS (bypass)", d & 32'h3, 0);
    rd0(32'h7C490020, d, r); $display("     adc_cnt seen %0d", d);
    rd0(32'h7C490028, d, r); check("dac_cnt", d, 100);
    // module mode bits (docsis: bit 11)
    gpio_dac <= 32'h800;
    repeat (20) @(posedge clk);
    rd0(32'h7C490018, d, r); check("STATUS (module)", d & 32'h3, `EXP_STATUS);
    n_dma = 0; n_dma_cp = 0;
    repeat (2000) @(posedge clk);
    $display("     RX DMA beats with the module selected: %0d, of them cpack %0d", n_dma, n_dma_cp);
    if (`EXP_STATUS != 0 && n_dma_cp != 0) begin errors = errors + 1; $display("FAIL cpack reached the DMA in module mode"); end
    gpio_dac <= 0;
    repeat (50) @(posedge clk);
    $display("DONE errors=%0d", errors);
    $finish;
  end
endmodule
