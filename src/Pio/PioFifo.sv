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
// SRAM: the memory is the IHP SG13CMOS5L dual-port SRAM macro RM_IHPSG13_2P_64x32_c2 (64 words x 32 bits, port A writes, port B
// reads every clock at the look-ahead address): the same synchronous read as the flop array or the block RAM, so nothing else
// changes. DEPTH must be 64.
//
// STAGED: a write does not become a word of the FIFO at once. It goes into the memory behind the words already there, out of
// sight (level, empty and the reader do not see it), until `commit` adds every word written since the last commit or drop to the
// FIFO at once, in order; `drop` forgets them. This is how a data frame of the host link waits for its checksum (DataPush) without
// a buffer of its own. `full` then means that the words and the waiting ones fill the memory. A waiting word is not read before
// the commit, and a word written a clock or more before it is in the memory by then; only a word written in the clock of the
// commit, to the address being read, goes through the bypass.
//
// `level` is the number of words (0..DEPTH), 10 bits so that DEPTH can reach 512.
`default_nettype none

module PioFifo #(
    parameter int DEPTH    = 4,
    parameter int BRAM_MIN = 64,             // depths from here on are inferred as block RAM
    parameter bit STAGED   = 1'b0,           // writes wait for commit (see above)
    parameter bit SRAM     = 1'b0            // the memory is the IHP dual-port SRAM macro (DEPTH 64)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        clear,
    input  logic        wrEn,
    input  logic [31:0] wrData,
    output logic        full,
    input  logic        commit,              // STAGED: the waiting words join the FIFO
    input  logic        drop,                // STAGED: the waiting words are forgotten
    input  logic        rdEn,
    output logic [31:0] rdData,
    output logic        empty,
    output logic [9:0]  level
);
    localparam int ADDR_BITS = $clog2(DEPTH);

    if (SRAM && DEPTH != 64) begin : gCheck
        $error("PioFifo: the SRAM macro RM_IHPSG13_2P_64x32_c2 holds 64 words, DEPTH is %0d", DEPTH);
    end

    logic [ADDR_BITS-1:0] wrPtr, rdPtr, rdAddr, wrAddr;
    logic [31:0]          memRd, bypassData;
    logic                 bypass;
    logic [9:0]           staged;            // STAGED: words written since the last commit or drop

    assign full  = (32'(level) + 32'(staged) == DEPTH);
    assign empty = (level == 0);

    logic doWr, doRd, doCommit;
    assign doWr     = wrEn && !full;
    assign doRd     = rdEn && !empty;
    assign doCommit = STAGED && commit;
    assign rdAddr   = doRd ? rdPtr + 1'b1 : rdPtr;           // the read pointer after this clock
    assign wrAddr   = wrPtr + ADDR_BITS'(staged);

    generate
        if (SRAM) begin : g
            RM_IHPSG13_2P_64x32_c2 macro (
                .A_CLK(clk), .A_MEN(1'b1), .A_WEN(doWr), .A_REN(1'b0), .A_ADDR(wrAddr), .A_DIN(wrData), .A_DLY(1'b1), .A_DOUT(),
                .B_CLK(clk), .B_MEN(1'b1), .B_WEN(1'b0), .B_REN(1'b1), .B_ADDR(rdAddr), .B_DIN(32'h0), .B_DLY(1'b1), .B_DOUT(memRd));
        end else if (DEPTH >= BRAM_MIN) begin : g
            (* ram_style = "block" *) logic [31:0] mem [DEPTH];
            always_ff @(posedge clk) begin
                if (doWr) mem[wrAddr] <= wrData;
                memRd <= mem[rdAddr];
            end
        end else begin : g
            logic [31:0] mem [DEPTH];
            always_ff @(posedge clk) begin
                if (doWr) mem[wrAddr] <= wrData;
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
            staged <= '0;
            bypass <= 1'b0;
        end else begin
            if (doRd) rdPtr <= rdPtr + 1'b1;
            if (STAGED) begin
                if (doCommit) begin
                    wrPtr  <= wrAddr + ADDR_BITS'(doWr);
                    level  <= level + staged + 10'(doWr) - 10'(doRd);
                    staged <= '0;
                end else begin
                    level  <= level - 10'(doRd);
                    staged <= drop ? '0 : staged + 10'(doWr);
                end
                bypass <= doCommit && doWr && (wrAddr == rdAddr);
            end else begin
                if (doWr) wrPtr <= wrPtr + 1'b1;
                level  <= level + 10'(doWr) - 10'(doRd);
                bypass <= doWr && (wrPtr == rdAddr);
            end
        end
        bypassData <= wrData;
    end
endmodule
