// Synchronous FIFO for the PIO engine (32-bit words, DEPTH must be a power of 2).
// Asynchronous read: rdData always shows the oldest word, so the engine can
// consume it in the same cycle it pops.
`default_nettype none

module PioFifo #(
    parameter DEPTH = 4
) (
    input  wire        clk,
    input  wire        rstN,
    input  wire        clear,
    input  wire        wrEn,
    input  wire [31:0] wrData,
    output wire        full,
    input  wire        rdEn,
    output wire [31:0] rdData,
    output wire        empty,
    output reg  [3:0]  level
);
    localparam ADDR_BITS = $clog2(DEPTH);

    reg [31:0]          mem [0:DEPTH-1];
    reg [ADDR_BITS-1:0] wrPtr, rdPtr;

    assign full   = (level == DEPTH);
    assign empty  = (level == 0);
    assign rdData = mem[rdPtr];

    wire doWr = wrEn && !full;
    wire doRd = rdEn && !empty;

    always @(posedge clk) begin
        if (!rstN || clear) begin
            wrPtr <= 0;
            rdPtr <= 0;
            level <= 0;
        end else begin
            if (doWr) begin
                mem[wrPtr] <= wrData;
                wrPtr      <= wrPtr + 1'b1;
            end
            if (doRd) rdPtr <= rdPtr + 1'b1;
            level <= level + (doWr ? 4'd1 : 4'd0) - (doRd ? 4'd1 : 4'd0);
        end
    end
endmodule
