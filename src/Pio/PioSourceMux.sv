// Source operand select shared by IN and MOV (same 3-bit encoding; 5 = STATUS
// is only meaningful for MOV, the caller ties status to 0 for IN).
`default_nettype none

module PioSourceMux
    import PioIsaPkg::*;
(
    input  srcSel_t     sel,
    input  logic [31:0] pins,    // pins rotated by inBase
    input  logic [31:0] x,
    input  logic [31:0] y,
    input  logic [31:0] isr,
    input  logic [31:0] osr,
    input  logic [31:0] status,
    input  logic [31:0] crc,     // the CRC register XOR crcXorOut
    output logic [31:0] value
);
    always_comb begin
        case (sel)
            SRC_PINS:    value = pins;
            SRC_X:       value = x;
            SRC_Y:       value = y;
            SRC_STATUS: value = status;
            SRC_CRC:     value = crc;
            SRC_ISR:     value = isr;
            SRC_OSR:     value = osr;
            default: value = 0;   // NULL and reserved
        endcase
    end
endmodule
