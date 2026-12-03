// Formal checker for PioFifo: the FIFO under test with free (solver-chosen) inputs, and a reference model beside it.
//
// Checks, for every input sequence (up to the bounded depth set in PioFifo.sby):
//   1. level / full / empty always match an independent occupancy counter (so nothing is lost, duplicated or over-filled)
//   2. first-word fall-through: whenever !empty, rdData is the oldest word (scoreboard on one arbitrary word, see below)
//   3. a write while full and a read while empty change nothing
//
// Scoreboard: the solver picks one word number `trackIdx` (anyconst). Its value is captured when the trackIdx-th word is
// accepted, and must be on rdData whenever it is the oldest word. As the choice is arbitrary, this holds for every word,
// so it proves the order and the data of the FIFO, including the bypass path, the look-ahead read and the pointer wrap.
`default_nettype none

module PioFifoFormal #(
    parameter int DEPTH    = 4,
    parameter int BRAM_MIN = 64
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        clear,
    input  logic        wrEn,
    input  logic [31:0] wrData,
    input  logic        rdEn
);
    logic        full, empty;
    logic [31:0] rdData;
    logic [9:0]  level;

    PioFifo #(.DEPTH(DEPTH), .BRAM_MIN(BRAM_MIN)) dut (.*);

    // ---- reference model: occupancy and word counters, from the accepted operations only ----
    localparam int CNT_W = 6;

    logic [CNT_W-1:0] modelLevel, wrCount, rdCount;
    logic             modelFull, modelEmpty, doWr, doRd, resetNow;
    logic [31:0]      trackData;
    logic             trackValid;

    (* anyconst *) logic [CNT_W-1:0] trackIdx;

    assign modelFull  = (modelLevel == CNT_W'(DEPTH));
    assign modelEmpty = (modelLevel == '0);
    assign doWr       = wrEn && !modelFull;
    assign doRd       = rdEn && !modelEmpty;
    assign resetNow   = !rstN || clear;

    always_ff @(posedge clk) begin
        if (resetNow) begin
            modelLevel <= '0;
            wrCount    <= '0;
            rdCount    <= '0;
            trackValid <= 1'b0;
        end else begin
            modelLevel <= modelLevel + CNT_W'(doWr) - CNT_W'(doRd);
            wrCount    <= wrCount + CNT_W'(doWr);
            rdCount    <= rdCount + CNT_W'(doRd);
            if (doWr && wrCount == trackIdx) begin
                trackData  <= wrData;
                trackValid <= 1'b1;
            end
        end
    end

    // ---- the design starts in reset, and the inputs are otherwise unconstrained ----
    logic pastValid = 1'b0;
    always_ff @(posedge clk) pastValid <= 1'b1;
    always_comb if (!pastValid) assume (!rstN);

    // ---- properties (the model registers are all reset together with the DUT, so they are in step after cycle 0) ----
    always_comb begin
        if (pastValid) begin
            assert (modelLevel <= CNT_W'(DEPTH));
            assert (level == 10'(modelLevel));
            assert (full  == modelFull);
            assert (empty == modelEmpty);

            // the oldest word is word number rdCount; if that is the tracked one, it must be on rdData
            if (!empty && rdCount == trackIdx) begin
                assert (trackValid);
                assert (rdData == trackData);
            end
        end
    end

    // a refused write or read leaves the level alone (checked one clock later)
    logic        prevRefused, prevResetNow;
    logic [9:0]  prevLevel;
    always_ff @(posedge clk) begin
        prevRefused  <= (wrEn && modelFull && !rdEn) || (rdEn && modelEmpty && !wrEn);
        prevResetNow <= resetNow;
        prevLevel    <= level;
        if (pastValid && prevRefused && !prevResetNow) assert (level == prevLevel);
    end

    // ---- reachability, so the proof cannot be vacuous ----
    always_comb begin
        cover (pastValid && full);
        cover (pastValid && !empty && rdCount == trackIdx && trackIdx >= CNT_W'(2 * DEPTH));  // a word after the pointers wrapped
        cover (pastValid && doWr && doRd && !empty);                                          // a push and a pop together
        cover (pastValid && doWr && modelEmpty && !doRd);                                     // the bypass case: write into empty
    end
endmodule
