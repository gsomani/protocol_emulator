// The program memory as an IHP SG13CMOS5L SRAM macro (RM_IHPSG13_1P_64x16_c2: 64 words x 16 bits, one port, registered read), in place of the flop
// array of PioProgramRam: the same words in about a fifth of the area. The macro has one port and a read that arrives one clock late, so:
//  * the engine does not give the address of its current instruction but that of the next one (PioEngine, PROG_SRAM), and reads `rdData` in the
//    following clock, when its pc has reached that address;
//  * a write (the loader writes only while the engine is stopped) takes the port's address and write enable, otherwise the port reads every
//    clock, so while the engine is stopped `rdData` is the word at the address it asks for (0): the first instruction is there when it starts.
// The loader writes the last word at least a byte time before it starts the engine, so the read of word 0 is never missed.
`default_nettype none

module PioProgramSram
    import PioIsaPkg::*;
(
    input  logic        clk,
    WritePortIf.target  wr,
    input  logic [PROG_ADDR_BITS-1:0] rdAddr,     // the address of the word wanted in the next clock
    output logic [15:0] rdData
);
    if (PROG_ADDR_BITS != 6) begin : g
        $error("PioProgramSram: the macro RM_IHPSG13_1P_64x16_c2 holds 64 words, PROG_ADDR_BITS is %0d", PROG_ADDR_BITS);
    end

    RM_IHPSG13_1P_64x16_c2 macro (
        .A_CLK(clk), .A_MEN(1'b1), .A_WEN(wr.wrEn), .A_REN(!wr.wrEn),
        .A_ADDR(wr.wrEn ? wr.addr : rdAddr), .A_DIN(wr.data), .A_DLY(1'b1), .A_DOUT(rdData));
endmodule
