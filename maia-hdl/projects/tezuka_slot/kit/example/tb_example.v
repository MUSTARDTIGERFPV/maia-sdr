// Testbench for the example module on its own socket (sim_module.sh runs it; the module must be called `tb`).
`timescale 1ns/100ps
module tb;
  reg clk = 0, rstn = 0;
  always #5 clk = ~clk;
  reg  [63:0] adc = 0;
  reg         adc_v = 0;
  wire [63:0] rx;
  wire        rx_v, rx_act, tx_act;
  reg  [31:0] awaddr = 0, wdata = 0, araddr = 0;
  reg         awvalid = 0, arvalid = 0;
  wire        awready, bvalid, arready, rvalid;
  wire [31:0] rdata, id;

  slot_rm dut (
    .clk(clk), .rstn(rstn), .tx_active(tx_act), .rx_active(rx_act), .id(id),
    .s_tx_tdata(64'd0), .s_tx_tvalid(1'b0), .m_dac_tready(1'b1),
    .s_adc_tdata(adc), .s_adc_tvalid(adc_v), .s_adc_tuser(48'd0),
    .m_rx_tdata(rx), .m_rx_tvalid(rx_v), .m_rx_tready(1'b1), .m_rx_room(16'd1023),
    .dac_cnt(48'd0), .gpio_dac(32'd0), .gpio_adc(32'd0),
    .s_axil_awaddr(awaddr), .s_axil_awvalid(awvalid), .s_axil_awready(awready),
    .s_axil_wdata(wdata), .s_axil_wstrb(4'hF), .s_axil_wvalid(awvalid), .s_axil_bvalid(bvalid), .s_axil_bready(1'b1),
    .s_axil_araddr(araddr), .s_axil_arvalid(arvalid), .s_axil_arready(arready),
    .s_axil_rdata(rdata), .s_axil_rvalid(rvalid), .s_axil_rready(1'b1));

  integer errors = 0;
  task check(input [255:0] what, input [63:0] got, input [63:0] exp);
    if (got !== exp) begin errors = errors + 1; $display("FAIL %0s: got %h expected %h", what, got, exp); end
    else $display("ok   %0s: %h", what, got);
  endtask
  task wr(input [31:0] a, input [31:0] d); begin
    @(posedge clk); awaddr <= a; wdata <= d; awvalid <= 1;
    @(posedge clk); while (!awready) @(posedge clk);
    awvalid <= 0; repeat (3) @(posedge clk);
  end endtask
  task rd(input [31:0] a, output [31:0] d); begin
    @(posedge clk); araddr <= a; arvalid <= 1;
    @(posedge clk); while (!rvalid) @(posedge clk);
    d = rdata; arvalid <= 0; repeat (3) @(posedge clk);
  end endtask
  task sample(input [63:0] x, output [63:0] y); begin
    @(posedge clk); adc <= x; adc_v <= 1;
    @(posedge clk); adc_v <= 0;
    @(posedge clk); while (!rx_v) @(posedge clk);
    y = rx;
  end endtask

  reg [31:0] d; reg [63:0] y;
  initial begin
    repeat (10) @(posedge clk); rstn <= 1; repeat (4) @(posedge clk);
    rd(32'h7C480000, d); check("magic", d, 32'h4D4F444C);
    rd(32'h7C480004, d); check("id", d, `SLOT_MODULE_ID);
    rd(32'h43C00004, d); check("other window reads 0", d, 0);
    check("idle after reset", {tx_act, rx_act}, 0);
    wr(32'h7C480108, 32'hCAFEF00D); rd(32'h7C480108, d); check("scratch", d, 32'hCAFEF00D);
    wr(32'h7C480104, 4); wr(32'h7C480100, 1);
    check("rx claimed", {tx_act, rx_act}, 1);
    sample({16'hF800, 16'h07FF, 16'hFFFF, 16'h0001}, y); check("shift 4", y, {16'h8000, 16'h7FF0, 16'hFFF0, 16'h0010});
    wr(32'h7C480104, 6);
    sample({16'hF800, 16'h07FF, 16'hFFFF, 16'h0001}, y); check("saturates", y, {16'h8000, 16'h7FFF, 16'hFFC0, 16'h0040});
    repeat (2) @(posedge clk);
    rd(32'h7C48010C, d); check("count", d, 2);
    rd(32'h7C480110, d); check("drops", d, 0);
    $display("DONE errors=%0d", errors);
    $finish;
  end
  initial begin #100000; $display("FAIL timeout"); $finish; end
endmodule
