// 32 x 16-bit PIO program memory: written by the host, read combinationally by
// the engine. Unwritten words are `jmp 0` (0x0000).
`default_nettype none

module PioProgramRam (
    input  logic        clk,
    input  logic        wrEn,
    input  logic [4:0]  wrAddr,
    input  logic [15:0] wrData,
    input  logic [4:0]  rdAddr,
    output logic [15:0] rdData
);
    logic [15:0] mem [0:31];

    // Plain `always`, not always_ff: the initial block below also writes mem, which
    // always_ff forbids. (A declaration initializer would avoid that but makes
    // sv2v flatten the array into one wide register that synthesis cannot map to RAM.)
    initial for (int i = 0; i < 32; i++) mem[i] = 16'h0000;
    always @(posedge clk) if (wrEn) mem[wrAddr] <= wrData;

    assign rdData = mem[rdAddr];
endmodule
