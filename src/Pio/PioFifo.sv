// Synchronous FIFO for the PIO engine and the host link (32-bit words, DEPTH a power of 2 up to 512).
//
// First-word fall-through: while !empty, rdData is the oldest word and rdEn pops it in the same cycle the engine uses it,
// as the engine needs (a `pull` takes the word on the clock it sees it). The words are in a memory with a synchronous read,
// which is what a block RAM is, so a depth of 64 or more (BRAM_MIN) is marked as block RAM: one Gowin B-SRAM holds 512 words.
// The read is a look-ahead: the address that is read at every clock is the one the read pointer will have after this clock,
// so a pop shows the next word on the following clock with no empty cycle in between. A word written to the address that is
// being read (into an empty FIFO, or the word behind the one being popped) cannot be in the memory yet: it is passed on from the
// write data (`bypass`). The look-ahead read and the bypass are registered, so rdData is a mux of two registers.
//
// `level` is the number of words (0..DEPTH), 10 bits so that DEPTH can reach 512.
`default_nettype none

module PioFifo #(
    parameter int DEPTH    = 4,
    parameter int BRAM_MIN = 64              // depths from here on are inferred as block RAM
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
    output logic [9:0]  level
);
    localparam int ADDR_BITS = $clog2(DEPTH);

    logic [ADDR_BITS-1:0] wrPtr, rdPtr, rdAddr;
    logic [31:0]          memRd, bypassData;
    logic                 bypass;

    assign full  = (32'(level) == DEPTH);
    assign empty = (level == 0);

    logic doWr, doRd;
    assign doWr   = wrEn && !full;
    assign doRd   = rdEn && !empty;
    assign rdAddr = doRd ? rdPtr + 1'b1 : rdPtr;           // the read pointer after this clock

    generate
        if (DEPTH >= BRAM_MIN) begin : g
            (* ram_style = "block" *) logic [31:0] mem [DEPTH];
            always_ff @(posedge clk) begin
                if (doWr) mem[wrPtr] <= wrData;
                memRd <= mem[rdAddr];
            end
        end else begin : g
            logic [31:0] mem [DEPTH];
            always_ff @(posedge clk) begin
                if (doWr) mem[wrPtr] <= wrData;
                memRd <= mem[rdAddr];
            end
        end
    endgenerate

    assign rdData = bypass ? bypassData : memRd;

    always_ff @(posedge clk) begin
        if (!rstN || clear) begin
            wrPtr  <= '0;
            rdPtr  <= '0;
            level  <= '0;
            bypass <= 1'b0;
        end else begin
            if (doWr) wrPtr <= wrPtr + 1'b1;
            if (doRd) rdPtr <= rdPtr + 1'b1;
            level  <= level + 10'(doWr) - 10'(doRd);
            bypass <= doWr && (wrPtr == rdAddr);
        end
        bypassData <= wrData;
    end
endmodule
