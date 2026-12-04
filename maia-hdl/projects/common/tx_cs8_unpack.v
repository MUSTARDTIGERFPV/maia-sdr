`timescale 1ns/100ps
// tx_cs8_unpack: TX mirror of tezuka's RX cs12_8mux packed-int8 mode.
//
// cs8_en (up_dac_gpio_out bit 8, synchronised here) selects the mode:
//   0 : BYPASS - everything passes through untouched.
//   1 : UNPACK 8-BIT - software enables only TX voltage0 in the IIO buffer (so util_upack2 delivers one 16-bit
//       word per sample on channel 0: low byte = I, high byte = Q) and then sets DAC channel 1's data select to
//       DMA. axi_ad9361 then raises dac_enable_q0; enable_q0_fifo hides it from the FIFO / upack so they stay
//       in one-channel mode, and each byte becomes the top 8 bits of its 16-bit DAC word (the DAC takes 12).
// The data path is combinational (no added latency); only cs8_en is registered.
module tx_cs8_unpack #(
    parameter DATA_WIDTH = 16
) (
    input                   clk,            // axi_ad9361/l_clk
    input                   cs8_en,         // from up_dac_gpio_out (AXI clock domain), quasi-static
    input                   enable_i0,
    input                   enable_q0,
    input  [DATA_WIDTH-1:0] I0,
    input  [DATA_WIDTH-1:0] Q0,
    output [DATA_WIDTH-1:0] data_out_i,
    output [DATA_WIDTH-1:0] data_out_q,
    output                  enable_q0_fifo  // to axi_ad9361_dac_fifo/dout_enable_1
);
    (* ASYNC_REG = "TRUE" *) reg [1:0] cs8_sync = 2'b00;
    always @(posedge clk) cs8_sync <= {cs8_sync[0], cs8_en};
    wire mode = cs8_sync[1];
    wire cs8  = mode & enable_i0;
    assign data_out_i     = cs8 ? {I0[7:0],  8'h00} : I0;
    assign data_out_q     = cs8 ? {I0[15:8], 8'h00} : Q0;
    assign enable_q0_fifo = enable_q0 & ~mode;
endmodule
