// Formal check of the PIO instruction set: PioExecute (with the two PioPinUpdate that apply its pin writes, as in PioEngine) against the
// independent reference model PioIsaSpec, for ONE step from any state.
//
// Every input is free: the state, the instruction word, the settings, the pins, the FIFO status and the IRQ flags. PioExecute has no
// registers, so the one-step check (depth 1) covers every program and every reachable state: it is a complete proof, not a bounded one.
//
// Assumed (and why it is sound):
//  * the state satisfies the engine's invariants (stateOk below). They hold after reset (all zero, osrCount 32), and the check asserts that
//    the next state satisfies them again whenever the current one does, so by induction they hold in every reachable state;
//  * the FIFO status is consistent (empty = level 0, full = level DEPTH, levels up to DEPTH), as PioFifo gives it (Formal/PioFifoFormal.sv);
//  * the settings are valid: side-set count up to 5 (at least 1 when optional), SET count up to 5, OUT count up to 32, STATUS source 0..2.
//    The host tools write only such settings; the loader does not check them (see the README).
//
// Task opN restricts the instruction to opcode N (one solver run per opcode, easier to read); task idle checks the clocks without a tick.
`default_nettype none

module PioExecuteFormal
    import PioStatePkg::*;
#(
    parameter int OPCODE     = -1,    // 0..7: only this opcode; -1: any
    parameter int SM_ID      = 0,
    parameter int FIFO_DEPTH = 64,       // the deepest FIFO of the chip
    parameter bit TICK_ONLY  = 1'b1   // 1: clocks with a divider tick; 0: clocks without one
) (
    input  logic        tick,
    input  logic [15:0] instr,
    input  logic [5:0]  wrapBottom, wrapTop,
    input  logic [2:0]  sideSetCount,
    input  logic        sideSetOpt, sideSetPindirs, relativeJumps,
    input  logic [4:0]  inBase, outBase, setBase, sideBase, jmpPin,
    input  logic [5:0]  outCount,
    input  logic [2:0]  setCount,
    input  logic        inShiftRight, outShiftRight, autoPush, autoPull,
    input  logic [4:0]  pushThresh, pullThresh,
    input  logic [1:0]  statusSel,
    input  logic [3:0]  statusN,
    input  logic        crcReflected, crcFeedIn, crcFeedOut,
    input  logic [31:0] crcPoly, crcInit, crcXorOut, crcResidue,
    input  pioState_t   st,
    input  logic [31:0] pinsOut, pinsDir,
    input  logic [7:0]  irqFlags,
    input  logic [31:0] pinsSync,
    input  logic        txEmpty, rxFull,
    input  logic [31:0] txRdData,
    input  logic [9:0]  txLevel, rxLevel
);
    // ---------------------------------------------------------------- the design
    PioProgramCfgIf progCfg ();
    PioPinCfgIf     pinCfg ();
    PioShiftCfgIf   shiftCfg ();
    assign progCfg.wrapBottom = wrapBottom;      assign progCfg.wrapTop        = wrapTop;
    assign progCfg.sideSetCount = sideSetCount;  assign progCfg.sideSetOpt     = sideSetOpt;
    assign progCfg.sideSetPindirs = sideSetPindirs;  assign progCfg.relativeJumps = relativeJumps;
    assign pinCfg.inBase = inBase;    assign pinCfg.outBase = outBase;    assign pinCfg.outCount = outCount;
    assign pinCfg.setBase = setBase;  assign pinCfg.setCount = setCount;  assign pinCfg.sideBase = sideBase;
    assign pinCfg.jmpPin = jmpPin;    assign pinCfg.pinsOutInit = '0;     assign pinCfg.pinsDirInit = '0;
    assign pinCfg.padOeInvert = '0;
    assign shiftCfg.inShiftRight = inShiftRight;  assign shiftCfg.outShiftRight = outShiftRight;
    assign shiftCfg.autoPush = autoPush;          assign shiftCfg.autoPull = autoPull;
    assign shiftCfg.pushThresh = pushThresh;      assign shiftCfg.pullThresh = pullThresh;
    assign shiftCfg.statusSel = statusSel;        assign shiftCfg.statusN = statusN;
    assign shiftCfg.joinRx = 1'b0;                // the FIFOs as they are (the join is PioEngineTb's)
    assign shiftCfg.crcReflected = crcReflected;  assign shiftCfg.crcFeedIn = crcFeedIn;  assign shiftCfg.crcFeedOut = crcFeedOut;
    assign shiftCfg.crcPoly = crcPoly;  assign shiftCfg.crcInit = crcInit;  assign shiftCfg.crcXorOut = crcXorOut;
    assign shiftCfg.crcResidue = crcResidue;

    pioState_t   nst;
    logic [7:0]  irqSet, irqClr;
    logic        txPop, rxPush;
    logic [31:0] rxPushData, nOut, nDir;
    PinWriteIf   levelReq ();
    PinWriteIf   dirReq ();
    PioExecute #(.SM_ID(SM_ID)) dut (
        .tick(tick), .instr(instr), .progCfg(progCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg),
        .st(st), .nst(nst), .irqFlags(irqFlags),
        .pinsSync(pinsSync), .txEmpty(txEmpty), .rxFull(rxFull), .txRdData(txRdData), .txLevel(txLevel), .rxLevel(rxLevel),
        .irqSet(irqSet), .irqClr(irqClr), .txPop(txPop), .rxPush(rxPush), .rxPushData(rxPushData),
        .levelReq(levelReq), .dirReq(dirReq));
    PioPinUpdate levelUpdate (.cur(pinsOut), .pinCfg(pinCfg), .req(levelReq), .next(nOut));
    PioPinUpdate dirUpdate   (.cur(pinsDir), .pinCfg(pinCfg), .req(dirReq),   .next(nDir));

    // ---------------------------------------------------------------- the reference
    pioState_t   sNst;
    logic [7:0]  sIrqSet, sIrqClr;
    logic        sTxPop, sRxPush;
    logic [31:0] sRxPushData, sOut, sDir;
    PioIsaSpec #(.SM_ID(SM_ID), .ADDR_BITS(PioIsaPkg::PROG_ADDR_BITS)) spec (
        .tick, .instr, .wrapBottom, .wrapTop, .sideSetCount, .sideSetOpt, .sideSetPindirs, .relativeJumps,
        .inBase, .outBase, .setBase, .sideBase, .jmpPin, .outCount, .setCount,
        .inShiftRight, .outShiftRight, .autoPush, .autoPull, .pushThresh, .pullThresh, .statusSel, .statusN,
        .crcReflected, .crcFeedIn, .crcFeedOut, .crcPoly, .crcInit, .crcXorOut, .crcResidue,
        .st, .pinsOut, .pinsDir, .irqFlags, .pinsSync, .txEmpty, .rxFull, .txRdData, .txLevel, .rxLevel,
        .nst(sNst), .nPinsOut(sOut), .nPinsDir(sDir), .irqSet(sIrqSet), .irqClr(sIrqClr),
        .txPop(sTxPop), .rxPush(sRxPush), .rxPushData(sRxPushData));

    // ---------------------------------------------------------------- state invariants
    logic [15:0] cur;
    assign cur = st.execValid ? st.execInstr : instr;

    function automatic logic isIrqWait(input logic [15:0] w);
        return w[15:13] == 3'b110 && !w[6] && w[5];
    endfunction

    // the counts are at most 32; an IRQ wait in progress belongs to the instruction being executed, which is an `irq wait` past its delay
    function automatic logic stateOk(input pioState_t s, input logic [15:0] w);
        return s.osrCount <= 6'd32 && s.isrCount <= 6'd32 && (!s.irqWaitActive || (isIrqWait(w) && s.delayCnt == 0));
    endfunction

    always_comb begin
        // ---- assumptions
        assume (stateOk(st, cur));
        assume (txLevel <= 10'(FIFO_DEPTH) && rxLevel <= 10'(FIFO_DEPTH));
        // an RX FIFO can be full at any depth up to FIFO_DEPTH (the chip's: 16 words, 64 joined)
        assume (txEmpty == (txLevel == 0) && (!rxFull || rxLevel != 0) && (rxLevel != 10'(FIFO_DEPTH) || rxFull));
        assume (sideSetCount <= 3'd5 && (!sideSetOpt || sideSetCount != 0));
        assume (setCount <= 3'd5 && outCount <= 6'd32 && statusSel != 2'd3);
        assume (tick == TICK_ONLY);
        if (OPCODE >= 0) assume (cur[15:13] == 3'(OPCODE));

        // ---- the step matches the reference
        assert (nst.pc            == sNst.pc);
        assert (nst.x             == sNst.x);
        assert (nst.y             == sNst.y);
        assert (nst.osr           == sNst.osr);
        assert (nst.isr           == sNst.isr);
        assert (nst.osrCount      == sNst.osrCount);
        assert (nst.isrCount      == sNst.isrCount);
        assert (nst.delayCnt      == sNst.delayCnt);
        assert (nst.execValid     == sNst.execValid);
        if (sNst.execValid) assert (nst.execInstr == sNst.execInstr);   // (only meaningful while valid)
        assert (nst.irqWaitActive == sNst.irqWaitActive);
        assert (nst.crc           == sNst.crc);
        assert (nst.crcOn         == sNst.crcOn);
        assert (nOut   == sOut);
        assert (nDir   == sDir);
        assert (irqSet == sIrqSet);
        assert (irqClr == sIrqClr);
        assert (txPop  == sTxPop);
        assert (rxPush == sRxPush);
        if (sRxPush) assert (rxPushData == sRxPushData);

        // ---- the invariants are kept: the counts stay in range, and an IRQ wait in progress keeps its instruction (same pc and EXEC
        // state, so the same word comes back from the program memory, which does not change while the engine runs)
        assert (nst.osrCount <= 6'd32 && nst.isrCount <= 6'd32);
        if (nst.irqWaitActive)
            assert (nst.pc == st.pc && nst.execValid == st.execValid && nst.execInstr == st.execInstr && nst.delayCnt == 0 && isIrqWait(cur));
    end
endmodule
