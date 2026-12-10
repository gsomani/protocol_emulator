// PROG_WORDS x 16-bit PIO program memory (PioIsaPkg): written by the host, read combinationally by
// the engine. Unwritten words are `jmp 0` (0x0000).
`default_nettype none

module PioProgramRam
    import PioIsaPkg::*;
(
    input  logic        clk,
    WritePortIf.target  wr,
    input  logic [PROG_ADDR_BITS-1:0] rdAddr,
    output logic [15:0] rdData
);
    logic [15:0] mem [0:PROG_WORDS-1];

    // Plain `always`, not always_ff: the initial block below also writes mem, which
    // always_ff forbids. (A declaration initializer would avoid that; the initial block
    // dates from the sv2v flow, where an initializer flattened the array into one wide
    // register that synthesis could not map to RAM.)
    initial for (int i = 0; i < PROG_WORDS; i++) mem[i] = 16'h0000;
    always @(posedge clk) if (wr.wrEn) mem[wr.addr] <= wr.data;

    assign rdData = mem[rdAddr];
endmodule
