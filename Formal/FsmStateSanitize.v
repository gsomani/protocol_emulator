// Techmap cells for Formal/AsicNetlist.eqy: the gold's (src/) state register of each state machine that synthesis re-encodes one-hot,
// with the codes the machine never takes made X (don't care) for the logic that reads it.
//
// Why: EQY cuts the designs at every matched flip-flop, so a partition sees the state register as a free input, also with the codes the
// RTL never assigns (HostUartRx: 5..7, HostResponder: 6..7). On those the RTL and the re-encoded netlist need not agree (the netlist's
// one-hot logic was synthesised for the reachable states only), and they do not. The RTL assigns the register only its enum constants
// (and resets it to the first), so the codes are unreachable after reset; an X there tells the miter that any gate value is fine.
// The flip-flop's own output (`raw`) is what the eqy file names core.<..>.state and matches: the cut stays at the flip-flop, the X is in
// front of the readers.
`default_nettype none

(* techmap_celltype = "$__UartStateDff" *)
module UartStateDff (CLK, D, Q);                 // HostUartRx: ST_IDLE .. ST_WAIT_HIGH = 0 .. 4
    parameter WIDTH        = 3;
    parameter CLK_POLARITY = 1'b1;
    input  wire       CLK;
    input  wire [2:0] D;
    output wire [2:0] Q;
    wire [2:0] raw;
    \$dff #(.WIDTH(3), .CLK_POLARITY(CLK_POLARITY)) ff (.CLK(CLK), .D(D), .Q(raw));
    assign Q = (raw <= 3'd4) ? raw : 3'bxxx;
endmodule

(* techmap_celltype = "$__RespStateDff" *)
module RespStateDff (CLK, D, Q);                 // HostResponder: ST_IDLE .. ST_SUM = 0 .. 5
    parameter WIDTH        = 3;
    parameter CLK_POLARITY = 1'b1;
    input  wire       CLK;
    input  wire [2:0] D;
    output wire [2:0] Q;
    wire [2:0] raw;
    \$dff #(.WIDTH(3), .CLK_POLARITY(CLK_POLARITY)) ff (.CLK(CLK), .D(D), .Q(raw));
    assign Q = (raw <= 3'd5) ? raw : 3'bxxx;
endmodule
