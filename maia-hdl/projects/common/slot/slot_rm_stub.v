// tezuka_slot: black-box declaration of the reconfigurable module, for the static synthesis. The modules that fill
// it (blank, lte, docsis) are synthesized out of context with the same port list.

`timescale 1ns/100ps

(* black_box *)
module slot_rm (
`include "slot_socket_ports.vh"
);
endmodule
