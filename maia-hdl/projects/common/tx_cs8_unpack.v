`timescale 1ns/100ps
// tx_cs8_unpack: TX mirror of tezuka's RX cs12_8mux packed-int8 mode.
//
// {enable_i0, enable_q0}:
//   2'b10 : UNPACK 8-BIT - the DMA carries one 16-bit word per sample on channel 0,
//           low byte = I, high byte = Q (two's complement). Each byte becomes the top
//           8 bits of its 16-bit DAC word (the AD9361 DAC takes the top 12).
//   else  : BYPASS - I0/Q0 passed through as-is.
// Combinational: sits between axi_ad9361_dac_fifo and axi_ad9361, adds no latency.
module tx_cs8_unpack #(
    parameter DATA_WIDTH = 16
) (
    input                   enable_i0,
    input                   enable_q0,
    input  [DATA_WIDTH-1:0] I0,
    input  [DATA_WIDTH-1:0] Q0,
    output [DATA_WIDTH-1:0] data_out_i,
    output [DATA_WIDTH-1:0] data_out_q
);
    wire cs8 = enable_i0 & ~enable_q0;
    assign data_out_i = cs8 ? {I0[7:0],  8'h00} : I0;
    assign data_out_q = cs8 ? {I0[15:8], 8'h00} : Q0;
endmodule
