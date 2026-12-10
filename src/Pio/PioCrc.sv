// The CRC unit's update (combinational): the register after `count` bits of an IN or OUT have been folded in, one bit at a time, in the order they go on the wire:
// least significant bit of the chunk first when that direction shifts right, most significant first when it shifts left. Only shifts of 1, 2, 4 and 8 bits feed the
// register (an IN or OUT of any other count leaves it alone): one chain of MAX_BITS steps, with a tap after 1, 2, 4 and 8 steps.
//
// The reference model is Tools/PioCrcModel.py. To be small and fast the register lives in one domain, in which every CRC looks the same: left-aligned in 32 bits, the
// feedback bit always bit 31, the polynomial the left-aligned one:
//
//   crc = (crc << 1) ^ (feedback ? poly : 0),   feedback = crc[31] ^ bit
//
// An MSB-first CRC of `width` bits is shifted up by 32 - width; a reflected one is its bit-reversal (reflected CRC is the MSB-first CRC of the bit-reversed register).
// The load frame carries poly, init, xorOut and residue already in this domain (PioFrame.py converts them), so nothing here shifts or masks: each step is one XOR and AND
// per bit, one LUT level, and the polynomial's zero low bits keep the unused low bits of the register zero.
`default_nettype none

module PioCrc #(
    parameter int MAX_BITS = 8         // the longest shift that feeds: 8 (taps at 1, 2, 4, 8; 16 would add a tap and 8 steps)
) (
    input  logic [31:0] crc,           // in the engine's domain
    /* verilator lint_off UNUSEDSIGNAL */  // only the low MAX_BITS bits of the chunk can feed
    input  logic [31:0] data,          // the bits shifted, right-aligned (bits above `count` are ignored)
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [5:0]  count,         // 1 .. 32
    input  logic        shiftRight,    // the direction of the shift: the order of the bits
    input  logic [31:0] poly,          // in the engine's domain
    output logic [31:0] next
);
    // bit i of the chunk in wire order: data[i] for a right shift, data[count - 1 - i] (MSB first) for a left shift
    logic [MAX_BITS-1:0] wireBits;
    always_comb begin
        wireBits = data[MAX_BITS-1:0];
        if (!shiftRight) begin
            case (count)
                6'd1:    wireBits = {{(MAX_BITS - 1){1'b0}}, data[0]};
                6'd2:    wireBits = {{(MAX_BITS - 2){1'b0}}, data[0], data[1]};
                6'd4:    wireBits = {{(MAX_BITS - 4){1'b0}}, data[0], data[1], data[2], data[3]};
                6'd8:    wireBits = {data[0], data[1], data[2], data[3], data[4], data[5], data[6], data[7]};
                default: wireBits = '0;
            endcase
        end
    end

    // the chain: step[i] is the register after i + 1 bits
    logic [31:0] step [0:MAX_BITS-1];
    always_comb begin
        logic [31:0] c;
        c = crc;
        for (int i = 0; i < MAX_BITS; i++) begin
            c       = {c[30:0], 1'b0} ^ ((c[31] ^ wireBits[i]) ? poly : 32'h0);
            step[i] = c;
        end
    end

    always_comb begin
        case (count)
            6'd1:    next = step[0];
            6'd2:    next = step[1];
            6'd4:    next = step[3];
            6'd8:    next = step[7];
            default: next = crc;
        endcase
    end
endmodule
