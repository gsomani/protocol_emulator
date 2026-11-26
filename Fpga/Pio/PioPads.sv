// Pad cells for the low N_PADS PIO pins: a pin whose direction bit is set drives
// its output level, otherwise it is released (high impedance) and the pad level
// is read back through pinsIn. Open-drain falls out of this: a program keeps the
// output at 0 and toggles the direction. Pins N_PADS and up read as 0.
`default_nettype none

module PioPads #(
    parameter int N_PADS = 8
) (
    inout  wire  [N_PADS-1:0] pad,
    input  logic [31:0]       pinsOut,
    input  logic [31:0]       pinsDir,
    output logic [31:0]       pinsIn
);
    genvar i;
    generate
        for (i = 0; i < N_PADS; i = i + 1) begin : padDrive
            assign pad[i] = pinsDir[i] ? pinsOut[i] : 1'bz;
        end
    endgenerate

    assign pinsIn = 32'(pad);
endmodule
