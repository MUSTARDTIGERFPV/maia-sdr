`timescale 1ns/100ps
// rx_dec_gain: x2 with saturation on the output of ADI's x8 decimator (rxdec.tcl). ADI's coefile_int.coe gives the
// decimator a passband gain of 0.5 (-6.02 dB); doubling it puts the /8 path at the full-rate level. Samples are
// 12-bit values in 16 bits (le:S12/16), so the result is clamped to -2048..2047 instead of wrapping.
// Combinational; it sits between the FIR output and the bypass mux, so the full-rate path is untouched.
module rx_dec_gain (
    input  [15:0] din,
    output [15:0] dout
);
    wire signed [16:0] x2 = {din[15], din} <<< 1;
    assign dout = (x2 > 17'sd2047)  ? 16'sd2047 :
                  (x2 < -17'sd2048) ? -16'sd2048 : x2[15:0];
endmodule
