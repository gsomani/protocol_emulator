// Synchronous FIFO for the PIO engine (32-bit words, DEPTH must be a power of 2).
// Asynchronous read: rdData always shows the oldest word, so the engine can
// consume it in the same cycle it pops.
`default_nettype none

module PioFifo #(
    parameter int DEPTH = 4
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        clear,
    input  logic        wrEn,
    input  logic [31:0] wrData,
    output logic        full,
    input  logic        rdEn,
    output logic [31:0] rdData,
    output logic        empty,
    output logic [3:0]  level
);
    localparam int ADDR_BITS = $clog2(DEPTH);

    logic [31:0]          mem [DEPTH];
    logic [ADDR_BITS-1:0] wrPtr, rdPtr;

    assign full   = (32'(level) == DEPTH);
    assign empty  = (level == 4'd0);
    assign rdData = mem[rdPtr];

    logic doWr, doRd;
    assign doWr = wrEn && !full;
    assign doRd = rdEn && !empty;

    always_ff @(posedge clk) begin
        if (!rstN || clear) begin
            wrPtr <= '0;
            rdPtr <= '0;
            level <= '0;
        end else begin
            if (doWr) begin
                mem[wrPtr] <= wrData;
                wrPtr      <= wrPtr + 1'b1;
            end
            if (doRd) rdPtr <= rdPtr + 1'b1;
            level <= level + 4'(doWr) - 4'(doRd);
        end
    end
endmodule
