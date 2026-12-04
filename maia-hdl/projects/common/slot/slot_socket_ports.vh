// tezuka_slot socket, interface version 1: the port list of the reconfigurable module `slot_rm`.
//
// Every module for the slot is `module slot_rm (`include "slot_socket_ports.vh");`, and the shell's black-box
// stub is the same. This file is the contract: a shell may change what it connects to these ports, a module may
// change how it uses them, but neither may change a name, width, direction or meaning without bumping the socket
// interface version. See SOCKET.md in plutosky-modules for the meaning of each port and what shell v1 ties off.
//
// Directions are as the module sees them. Unless noted, everything is synchronous to `clk`.

  // ---------------------------------------------------------------- basic
  input  wire        clk,             // FCLK0, 100 MHz
  input  wire        rstn,            // active low, synchronous to clk; low while the slot is reset or reloaded

  // TX: the TX DMA stream in, samples out towards the DAC (through the shell's TX clock-crossing FIFO)
  input  wire [63:0] s_tx_tdata,
  input  wire        s_tx_tvalid,
  output wire        s_tx_tready,
  output wire [63:0] m_dac_tdata,     // {Q1, I1, Q0, I0}, int16 each
  output wire        m_dac_tvalid,
  input  wire        m_dac_tready,
  output wire        tx_active,       // 1: the module owns the TX path; 0: the shell bypasses it (DMA -> DAC)

  // RX: one beat per ADC sample (before the shell's x8 decimator), no back-pressure
  input  wire [63:0] s_adc_tdata,     // {Q1, I1, Q0, I0} as the ADC FIFO delivers them (12-bit, sign-extended)
  input  wire        s_adc_tvalid,
  input  wire [47:0] s_adc_tuser,     // adc_cnt: this sample's index since the last tb_sync
  output wire [63:0] m_rx_tdata,      // records towards the RX DMA (through the shell's 1024-beat FIFO)
  output wire        m_rx_tvalid,
  input  wire        m_rx_tready,
  input  wire [15:0] m_rx_room,       // beats the module may still write into that FIFO
  output wire        rx_active,       // 1: the RX DMA gets m_rx; 0: it gets the shell's packed samples

  // timebase, GPIO copies, identity
  input  wire [47:0] dac_cnt,         // samples the DAC path has taken since the last tb_sync (a coherent snapshot)
  output wire        tb_sync,         // one-cycle pulse: zero adc_cnt and dac_cnt in the same sample-clock cycle
  input  wire [31:0] gpio_dac,        // axi_ad9361 DAC GPIO out (0x790240BC), read-only copy
  input  wire [31:0] gpio_adc,        // axi_ad9361 ADC GPIO out (0x790200BC), read-only copy
  output wire [31:0] id,              // module ID; shown in ADC register 0xB8 while the slot is coupled

  // register access: AXI4-Lite slave, full 32-bit PS addresses (the shell decides which apertures reach it)
  input  wire [31:0] s_axil_awaddr,
  input  wire        s_axil_awvalid,
  output wire        s_axil_awready,
  input  wire [31:0] s_axil_wdata,
  input  wire [ 3:0] s_axil_wstrb,
  input  wire        s_axil_wvalid,
  output wire        s_axil_wready,
  output wire [ 1:0] s_axil_bresp,
  output wire        s_axil_bvalid,
  input  wire        s_axil_bready,
  input  wire [31:0] s_axil_araddr,
  input  wire        s_axil_arvalid,
  output wire        s_axil_arready,
  output wire [31:0] s_axil_rdata,
  output wire [ 1:0] s_axil_rresp,
  output wire        s_axil_rvalid,
  input  wire        s_axil_rready,

  // ---------------------------------------------------------------- optional (maia); shell v1 may tie these off
  input  wire        samp_clk,        // util_ad9361_divclk: the sample-rate clock
  input  wire        samp_rstn,       // active low, synchronous to samp_clk
  input  wire [63:0] adc_raw_data,    // ADC FIFO output {Q1, I1, Q0, I0}, samp_clk, before the decimator
  input  wire        adc_raw_valid,
  output wire [31:0] m_iq_data,       // {Q, I} int16: replacement IQ for the IIO RX1 path, samp_clk
  output wire        m_iq_valid,      //   (used only when the shell's GPIO0 target is "module")
  input  wire [ 2:0] aux_clk,         // 62.5, 125, 187.5 MHz from the shell's clock generator
  input  wire [ 2:0] aux_rstn,        // active low, synchronous to the matching aux_clk

  // DDR master 0: AXI3, to HP1, clocked by aux_clk[0]; the shell guards the addresses
  output wire [ 5:0] m_axi0_awid,
  output wire [31:0] m_axi0_awaddr,
  output wire [ 3:0] m_axi0_awlen,
  output wire [ 2:0] m_axi0_awsize,
  output wire [ 1:0] m_axi0_awburst,
  output wire [ 1:0] m_axi0_awlock,
  output wire [ 3:0] m_axi0_awcache,
  output wire [ 2:0] m_axi0_awprot,
  output wire [ 3:0] m_axi0_awqos,
  output wire        m_axi0_awvalid,
  input  wire        m_axi0_awready,
  output wire [ 5:0] m_axi0_wid,
  output wire [63:0] m_axi0_wdata,
  output wire [ 7:0] m_axi0_wstrb,
  output wire        m_axi0_wlast,
  output wire        m_axi0_wvalid,
  input  wire        m_axi0_wready,
  input  wire [ 5:0] m_axi0_bid,
  input  wire [ 1:0] m_axi0_bresp,
  input  wire        m_axi0_bvalid,
  output wire        m_axi0_bready,
  output wire [ 5:0] m_axi0_arid,
  output wire [31:0] m_axi0_araddr,
  output wire [ 3:0] m_axi0_arlen,
  output wire [ 2:0] m_axi0_arsize,
  output wire [ 1:0] m_axi0_arburst,
  output wire [ 1:0] m_axi0_arlock,
  output wire [ 3:0] m_axi0_arcache,
  output wire [ 2:0] m_axi0_arprot,
  output wire [ 3:0] m_axi0_arqos,
  output wire        m_axi0_arvalid,
  input  wire        m_axi0_arready,
  input  wire [ 5:0] m_axi0_rid,
  input  wire [63:0] m_axi0_rdata,
  input  wire [ 1:0] m_axi0_rresp,
  input  wire        m_axi0_rlast,
  input  wire        m_axi0_rvalid,
  output wire        m_axi0_rready,

  // DDR master 1: AXI3, to the HP2 interconnect, clocked by clk; the shell guards the addresses
  output wire [ 5:0] m_axi1_awid,
  output wire [31:0] m_axi1_awaddr,
  output wire [ 3:0] m_axi1_awlen,
  output wire [ 2:0] m_axi1_awsize,
  output wire [ 1:0] m_axi1_awburst,
  output wire [ 1:0] m_axi1_awlock,
  output wire [ 3:0] m_axi1_awcache,
  output wire [ 2:0] m_axi1_awprot,
  output wire [ 3:0] m_axi1_awqos,
  output wire        m_axi1_awvalid,
  input  wire        m_axi1_awready,
  output wire [ 5:0] m_axi1_wid,
  output wire [63:0] m_axi1_wdata,
  output wire [ 7:0] m_axi1_wstrb,
  output wire        m_axi1_wlast,
  output wire        m_axi1_wvalid,
  input  wire        m_axi1_wready,
  input  wire [ 5:0] m_axi1_bid,
  input  wire [ 1:0] m_axi1_bresp,
  input  wire        m_axi1_bvalid,
  output wire        m_axi1_bready,
  output wire [ 5:0] m_axi1_arid,
  output wire [31:0] m_axi1_araddr,
  output wire [ 3:0] m_axi1_arlen,
  output wire [ 2:0] m_axi1_arsize,
  output wire [ 1:0] m_axi1_arburst,
  output wire [ 1:0] m_axi1_arlock,
  output wire [ 3:0] m_axi1_arcache,
  output wire [ 2:0] m_axi1_arprot,
  output wire [ 3:0] m_axi1_arqos,
  output wire        m_axi1_arvalid,
  input  wire        m_axi1_arready,
  input  wire [ 5:0] m_axi1_rid,
  input  wire [63:0] m_axi1_rdata,
  input  wire [ 1:0] m_axi1_rresp,
  input  wire        m_axi1_rlast,
  input  wire        m_axi1_rvalid,
  output wire        m_axi1_rready,

  output wire        irq,             // to IRQ_F2P[11] (the stock maia UIO interrupt)
  output wire [ 2:0] ctrl_in          // ORed into the AD9361 CTRL_IN1-3 lines (PS GPIO 9-11)
