// Source operand select shared by IN and MOV (same 3-bit encoding; 5 = STATUS
// is only meaningful for MOV, the caller ties status to 0 for IN).
`default_nettype none

module PioSourceMux (
    input  logic [2:0]  sel,
    input  logic [31:0] pins,    // pins rotated by inBase
    input  logic [31:0] x,
    input  logic [31:0] y,
    input  logic [31:0] isr,
    input  logic [31:0] osr,
    input  logic [31:0] status,
    output logic [31:0] value
);
    always_comb begin
        case (sel)
            3'b000:  value = pins;
            3'b001:  value = x;
            3'b010:  value = y;
            3'b101:  value = status;
            3'b110:  value = isr;
            3'b111:  value = osr;
            default: value = 32'd0;   // NULL and reserved
        endcase
    end
endmodule
