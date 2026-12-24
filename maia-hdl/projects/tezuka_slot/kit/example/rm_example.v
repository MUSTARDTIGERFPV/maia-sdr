// Slot module `example`: digital gain on the RX path, controlled by registers. Copy this directory to start a module.
//
// When CTRL bit 0 is set, the module claims the RX DMA and sends every ADC sample shifted left by SHIFT bits, with
// saturation. The ADC is 12 bits sign-extended to 16, so SHIFT = 4 brings full scale to full scale. When it is
// clear, and for TX always, the shell bypasses the module and the board behaves like a plain SDR.
//
// Registers (module window 0x7C480000). 0x00-0x14 are the identity block every module must have:
//   0x000 MAGIC 0x4D4F444C  0x004 ID  0x008 VERSION  0x00C SOCKET (1)  0x010 CAPS (0)  0x014 BEAT
//   0x100 CTRL    rw  bit 0: enable
//   0x104 SHIFT   rw  bits 3:0
//   0x108 SCRATCH rw
//   0x10C COUNT   r   samples sent to the RX DMA since enable
//   0x110 DROPS   r   samples lost because the shell's record FIFO was full

`timescale 1ns/100ps
`ifndef SLOT_MODULE_ID
`define SLOT_MODULE_ID 32'h45584D31
`endif

module slot_rm (
`include "slot_socket_ports.vh"
);
  localparam [31:0] VERSION = 32'd1;

  // ---------------------------------------------------------------- registers
  reg         enable;
  reg  [ 3:0] shift;
  reg  [31:0] scratch, count, drops, beat;

  reg         awready, wready, bvalid, arready, rvalid;
  reg  [31:0] rdata;
  assign s_axil_awready = awready;
  assign s_axil_wready  = wready;
  assign s_axil_bvalid  = bvalid;
  assign s_axil_bresp   = 2'b00;
  assign s_axil_arready = arready;
  assign s_axil_rvalid  = rvalid;
  assign s_axil_rdata   = rdata;
  assign s_axil_rresp   = 2'b00;

  // addresses are full PS addresses; decode the window so the second window (0x43C00000) reads 0
  wire rd_hit = (s_axil_araddr[31:16] == 16'h7C48) && (s_axil_araddr[15:9] == 7'd0);
  wire wr_hit = (s_axil_awaddr[31:16] == 16'h7C48) && (s_axil_awaddr[15:9] == 7'd0);

  reg [31:0] rmux;
  always @(*) begin
    case (s_axil_araddr[8:2])
      7'h00: rmux = 32'h4D4F444C;           // "MODL"
      7'h01: rmux = `SLOT_MODULE_ID;
      7'h02: rmux = VERSION;
      7'h03: rmux = 32'd1;                  // socket interface version
      7'h04: rmux = 32'd0;                  // CAPS
      7'h05: rmux = beat;
      7'h40: rmux = {31'd0, enable};
      7'h41: rmux = {28'd0, shift};
      7'h42: rmux = scratch;
      7'h43: rmux = count;
      7'h44: rmux = drops;
      default: rmux = 32'd0;
    endcase
  end

  always @(posedge clk) begin
    if (!rstn) begin
      awready <= 1'b0; wready <= 1'b0; bvalid <= 1'b0; arready <= 1'b0; rvalid <= 1'b0; rdata <= 32'd0;
      enable <= 1'b0; shift <= 4'd0; scratch <= 32'd0;
    end else begin
      awready <= 1'b0;
      wready  <= 1'b0;
      arready <= 1'b0;
      if (bvalid) begin
        if (s_axil_bready) bvalid <= 1'b0;
      end else if (!awready && s_axil_awvalid && s_axil_wvalid) begin
        awready <= 1'b1; wready <= 1'b1; bvalid <= 1'b1;
        if (wr_hit && s_axil_wstrb == 4'hF)
          case (s_axil_awaddr[8:2])
            7'h40: enable  <= s_axil_wdata[0];
            7'h41: shift   <= s_axil_wdata[3:0];
            7'h42: scratch <= s_axil_wdata;
            default: ;
          endcase
      end
      if (rvalid) begin
        if (s_axil_rready) rvalid <= 1'b0;
      end else if (!arready && s_axil_arvalid) begin
        arready <= 1'b1; rvalid <= 1'b1;
        rdata <= rd_hit ? rmux : 32'd0;    // answer every address: silence costs the caller a 10 us timeout
      end
    end
  end

  // ---------------------------------------------------------------- RX: shift with saturation, two clocks
  function [15:0] sat(input signed [30:0] x);
    sat = (x > 31'sd32767) ? 16'h7FFF : (x < -31'sd32768) ? 16'h8000 : x[15:0];
  endfunction

  reg  signed [30:0] wide [0:3];
  reg  [63:0] out_data;
  reg         v1, v2;
  integer i;
  always @(posedge clk) begin
    for (i = 0; i < 4; i = i + 1) begin
      wide[i] <= $signed({{15{s_adc_tdata[16*i+15]}}, s_adc_tdata[16*i +: 16]}) <<< shift;
      out_data[16*i +: 16] <= sat(wide[i]);
    end
    v1 <= rstn & enable & s_adc_tvalid;
    v2 <= rstn & enable & v1;
    beat <= rstn ? beat + 1'b1 : 32'd0;
    if (!rstn || !enable) begin
      count <= 32'd0; drops <= 32'd0;
    end else if (v2) begin
      if (m_rx_tready) count <= count + 1'b1; else drops <= drops + 1'b1;
    end
  end
  assign m_rx_tdata  = out_data;
  assign m_rx_tvalid = v2;
  assign rx_active   = enable;

  // ---------------------------------------------------------------- not used: TX (the shell bypasses), timebase
  assign s_tx_tready  = 1'b0;
  assign m_dac_tdata  = 64'd0;
  assign m_dac_tvalid = 1'b0;
  assign tx_active    = 1'b0;
  assign tb_sync      = 1'b0;
  assign id           = `SLOT_MODULE_ID;

`include "slot_tieoff_optional.vh"
endmodule
