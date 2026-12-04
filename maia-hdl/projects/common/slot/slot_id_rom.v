// tezuka_slot: the module identity ROM every slot module carries, as an AXI4-Lite slave on the socket's s_axil.
//
// It answers every address the shell forwards (OKAY; reads of anything but the ROM are 0, writes are ignored),
// so a module without other registers never makes the shell time out. Offsets from the module window 0x7C480000:
//   0x00 MAGIC   0x4D4F444C ("MODL")
//   0x04 ID      module ID (also on the socket's `id` port, hence ADC register 0xB8)
//   0x08 VERSION module version
//   0x0C SOCKET  socket interface version the module was built for (1)
//   0x10 CAPS    bit 0 uses the DDR masters, 1 uses irq, 2 uses m_iq, 3 wants GPIO0 (ADC GPIO bit 0)
//   0x14 BEAT    heartbeat: clk cycles since the module left reset

`timescale 1ns/100ps

module slot_id_rom #(
  parameter [31:0] MODULE_ID = 32'h0,
  parameter [31:0] VERSION   = 32'h1,
  parameter [31:0] CAPS      = 32'h0,
  parameter [31:0] BASE      = 32'h7C480000
) (
  input  wire        clk,
  input  wire        rstn,
  input  wire [31:0] s_axil_awaddr,
  input  wire        s_axil_awvalid,
  output reg         s_axil_awready,
  input  wire [31:0] s_axil_wdata,
  input  wire [ 3:0] s_axil_wstrb,
  input  wire        s_axil_wvalid,
  output reg         s_axil_wready,
  output wire [ 1:0] s_axil_bresp,
  output reg         s_axil_bvalid,
  input  wire        s_axil_bready,
  input  wire [31:0] s_axil_araddr,
  input  wire        s_axil_arvalid,
  output reg         s_axil_arready,
  output reg  [31:0] s_axil_rdata,
  output wire [ 1:0] s_axil_rresp,
  output reg         s_axil_rvalid,
  input  wire        s_axil_rready
);
  assign s_axil_bresp = 2'b00;
  assign s_axil_rresp = 2'b00;

  reg [31:0] beat;
  always @(posedge clk) beat <= rstn ? beat + 1'b1 : 32'd0;

  wire in_rom = (s_axil_araddr[31:5] == BASE[31:5]);
  reg [31:0] rom;
  always @(*) begin
    case (s_axil_araddr[4:2])
      3'd0: rom = 32'h4D4F444C;
      3'd1: rom = MODULE_ID;
      3'd2: rom = VERSION;
      3'd3: rom = 32'd1;
      3'd4: rom = CAPS;
      3'd5: rom = beat;
      default: rom = 32'd0;
    endcase
  end

  always @(posedge clk) begin
    if (!rstn) begin
      s_axil_awready <= 1'b0; s_axil_wready <= 1'b0; s_axil_bvalid <= 1'b0;
      s_axil_arready <= 1'b0; s_axil_rvalid <= 1'b0; s_axil_rdata <= 32'd0;
    end else begin
      s_axil_awready <= 1'b0;
      s_axil_wready <= 1'b0;
      s_axil_arready <= 1'b0;
      if (s_axil_bvalid && s_axil_bready) s_axil_bvalid <= 1'b0;
      else if (!s_axil_bvalid && !s_axil_awready && s_axil_awvalid && s_axil_wvalid) begin
        s_axil_awready <= 1'b1; s_axil_wready <= 1'b1; s_axil_bvalid <= 1'b1;
      end
      if (s_axil_rvalid && s_axil_rready) s_axil_rvalid <= 1'b0;
      else if (!s_axil_rvalid && !s_axil_arready && s_axil_arvalid) begin
        s_axil_arready <= 1'b1; s_axil_rvalid <= 1'b1;
        s_axil_rdata <= in_rom ? rom : 32'd0;
      end
    end
  end
endmodule
