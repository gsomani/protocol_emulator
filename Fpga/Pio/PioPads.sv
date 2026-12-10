// Pad cells for the low N_PADS PIO pins: a pin whose direction bit is set drives
// its output level, otherwise it is released (high impedance) and the pad level
// is read back through pinsIn. Open-drain falls out of this: a program keeps the
// output at 0 and toggles the direction. Pins N_PADS and up read as 0.
//
// While `enable` is low (the engine is stopped, for instance while a new program
// loads) every pad is released, so a half-loaded configuration cannot pull a bus low.
//
// oeInvert[n] = 1 inverts the output enable of pad n (the RP2040 GPIO
// "oeover = invert"): the pad drives its output when the direction bit is 0 and
// is released when it is 1. The stock I2C program relies on it: with the output
// at 0, a 1 written to the direction releases the line (it floats high through
// the pull-up) and a 0 pulls it low.
//
// Plain ports, not a PioPinsIf: sv2v, which made the ASIC's Verilog until December
// 2026, inlined a module with an interface port into its parent and turned an inout
// into a one-way connection, which would stop the pad level (and the pull-up) from
// reaching pinsIn. The parent connects the members of its PioPinsIf here.
`default_nettype none

module PioPads #(
    parameter int N_PADS = 8
) (
    inout  wire  [N_PADS-1:0] pad,
    input  logic              enable,         // low (engine stopped, e.g. while a program loads): every pad is released
    input  logic [N_PADS-1:0] oeInvert,
    /* verilator lint_off UNUSEDSIGNAL */  // the engine's 32-bit buses, only the pad-count low bits drive pads
    input  logic [31:0]       pinsOut,
    input  logic [31:0]       pinsDir,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0]       pinsIn
);
    genvar i;
    generate
        for (i = 0; i < N_PADS; i = i + 1) begin : padDrive
            assign pad[i] = (enable && (pinsDir[i] ^ oeInvert[i])) ? pinsOut[i] : 1'bz;
        end
    endgenerate

    assign pinsIn = 32'(pad);
endmodule
