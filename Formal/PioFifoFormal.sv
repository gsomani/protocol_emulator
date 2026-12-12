// Formal checker for PioFifo: the FIFO under test with free (solver-chosen) inputs, and a reference model beside it.
//
// Checks, for every input sequence (up to the bounded depth set in PioFifo.sby):
//   1. level / full / empty always match an independent occupancy counter (so nothing is lost, duplicated or over-filled)
//   2. first-word fall-through: whenever !empty, rdData is the oldest word (scoreboard on one arbitrary word, see below)
//   3. a write while full and a read while empty change nothing
//
// Scoreboard: the solver picks one word number `trackIdx` (a free input held constant by an assumption). Its value is captured when the trackIdx-th word is
// accepted, and must be on rdData whenever it is the oldest word. As the choice is arbitrary, this holds for every word,
// so it proves the order and the data of the FIFO, including the bypass path, the look-ahead read and the pointer wrap.
//
// Unbounded proof (task prove, k-induction): the word counters wrap (CNT_W bits, more than twice DEPTH, so a word number
// modulo 2^CNT_W still names one word among those in the FIFO). The induction invariants are below (the model agrees with
// itself and with the read pointer, and the tracked word, while it is in the FIFO, is in the memory at its slot) and in
// PioFifo itself (`ifdef FORMAL`: the pointers, the level and the output registers agree).
`default_nettype none

module PioFifoFormal #(
    parameter int DEPTH    = 4,
    parameter int BRAM_MIN = 64,
    parameter bit STAGED   = 1'b0
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        clear,
    input  logic        wrEn,
    input  logic [31:0] wrData,
    input  logic        commit,       // STAGED: free; otherwise held low
    input  logic        drop,
    input  logic        rdEn,
    input  logic [5:0]  trackIdx      // the tracked word number: free, but held constant (assumed below)
);
    logic        full, empty;
    logic [31:0] rdData;
    logic [9:0]  level;

    localparam int ADDR_BITS = $clog2(DEPTH);

    PioFifo #(.DEPTH(DEPTH), .BRAM_MIN(BRAM_MIN), .STAGED(STAGED)) dut (.*);

    // ---- reference model: occupancy and word counters, from the accepted operations only ----
    localparam int CNT_W = 6;

    // STAGED: a write takes the word number wrCount + modelStaged and waits (pendData, pendValid for the tracked number) until a
    // commit makes the waiting words words of the FIFO (wrCount moves past them) or a drop forgets them (their numbers are free again)
    logic [CNT_W-1:0] modelLevel, wrCount, rdCount, modelStaged, wrNumber;
    logic             modelFull, modelEmpty, doWr, doRd, doCommit, doDrop, resetNow;
    logic [31:0]      trackData, pendData;
    logic             trackValid, pendValid;

    assign modelFull  = (modelLevel + modelStaged == CNT_W'(DEPTH));
    assign modelEmpty = (modelLevel == '0);
    assign doWr       = wrEn && !modelFull;
    assign doRd       = rdEn && !modelEmpty;
    assign doCommit   = STAGED && commit;
    assign doDrop     = STAGED && drop && !commit;
    assign resetNow   = !rstN || clear;
    assign wrNumber   = wrCount + modelStaged;

    always_ff @(posedge clk) begin
        if (resetNow) begin
            modelLevel  <= '0;
            modelStaged <= '0;
            wrCount     <= '0;
            rdCount     <= '0;
            trackValid  <= 1'b0;
            pendValid   <= 1'b0;
        end else begin
            rdCount <= rdCount + CNT_W'(doRd);
            if (!STAGED) begin
                modelLevel <= modelLevel + CNT_W'(doWr) - CNT_W'(doRd);
                wrCount    <= wrCount + CNT_W'(doWr);
                if (doWr && wrCount == trackIdx) begin
                    trackData  <= wrData;
                    trackValid <= 1'b1;
                end
            end else if (doCommit) begin
                modelLevel  <= modelLevel + modelStaged + CNT_W'(doWr) - CNT_W'(doRd);
                wrCount     <= wrNumber + CNT_W'(doWr);
                modelStaged <= '0;
                pendValid   <= 1'b0;
                if (doWr && wrNumber == trackIdx) begin
                    trackData  <= wrData;
                    trackValid <= 1'b1;
                end else if (pendValid) begin
                    trackData  <= pendData;
                    trackValid <= 1'b1;
                end
            end else begin
                modelLevel  <= modelLevel - CNT_W'(doRd);
                modelStaged <= doDrop ? '0 : modelStaged + CNT_W'(doWr);
                if (doDrop) begin
                    pendValid <= 1'b0;
                end else if (doWr && wrNumber == trackIdx) begin
                    pendData  <= wrData;
                    pendValid <= 1'b1;
                end
            end
        end
    end

    // ---- the design starts in reset, and the inputs are otherwise unconstrained ----
    logic pastValid = 1'b0;
    always_ff @(posedge clk) pastValid <= 1'b1;
    logic [CNT_W-1:0] prevTrackIdx;
    always_ff @(posedge clk) prevTrackIdx <= trackIdx;
    always_comb begin
        if (!pastValid) assume (!rstN);
        else            assume (trackIdx == prevTrackIdx);
        if (!STAGED) assume (!commit && !drop);
    end

    logic trackInFifo;
    assign trackInFifo = CNT_W'(trackIdx - rdCount) < modelLevel;

    // ---- properties (the model registers are all reset together with the DUT, so they are in step after cycle 0) ----
    always_comb begin
        if (pastValid) begin
            assert (modelLevel <= CNT_W'(DEPTH) && modelStaged <= CNT_W'(DEPTH) && modelLevel + modelStaged <= CNT_W'(DEPTH));
            assert (level == 10'(modelLevel));
            assert (full  == modelFull);
            assert (empty == modelEmpty);

            // the oldest word is word number rdCount; if that is the tracked one, it must be on rdData
            if (!empty && rdCount == trackIdx) begin
                assert (trackValid);
                assert (rdData == trackData);
            end

            // induction invariants. The counters and the pointers agree; the output registers hold the word at the read pointer (from the
            // bypass register, or from the memory read); the tracked word, while it is in the FIFO (its number is one of rdCount ..
            // rdCount + level - 1), is in the memory at its slot
            assert (modelLevel == wrCount - rdCount);
            assert (dut.rdPtr == ADDR_BITS'(rdCount));
            assert (dut.wrPtr == ADDR_BITS'(wrCount));
            assert (dut.staged == 10'(modelStaged));
            if (!STAGED) assert (modelStaged == '0 && !pendValid);
            assert (pendValid == (CNT_W'(trackIdx - wrCount) < modelStaged));  // every waiting number was written
            if (pendValid) begin                                           // the tracked word waits, in the memory at its slot
                assert (dut.g.mem[ADDR_BITS'(trackIdx)] == pendData);
            end
            if (dut.bypass) assert (!empty && dut.bypassData == dut.g.mem[dut.rdPtr]);
            else if (!empty) assert (dut.memRd == dut.g.mem[dut.rdPtr]);
            if (trackInFifo) begin
                assert (trackValid);
                assert (dut.g.mem[ADDR_BITS'(trackIdx)] == trackData);
            end
        end
    end

    // a refused write or read leaves the level alone (checked one clock later)
    logic        prevRefused, prevResetNow;
    logic [9:0]  prevLevel;
    always_ff @(posedge clk) begin
        prevRefused  <= ((wrEn && modelFull && !rdEn) || (rdEn && modelEmpty && !wrEn)) && !STAGED;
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
        if (STAGED) begin
            cover (pastValid && doCommit && modelStaged >= 2'd2);                             // a commit of two waiting words
            cover (pastValid && doCommit && doWr && modelEmpty);                              // a write in the commit's clock, into empty
            cover (pastValid && !empty && rdCount == trackIdx && trackIdx >= CNT_W'(DEPTH) && modelStaged != '0);
        end
    end
endmodule
