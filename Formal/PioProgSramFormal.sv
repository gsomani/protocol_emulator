// Formal miter: a PioBlock with the program in flops (PROG_SRAM = 0, the FPGA build: combinational read of the current pc) against one with
// the program in the IHP SRAM macro (PROG_SRAM = 1, the ASIC: registered read, the engine asks for the next pc a clock early). Both get
// the same inputs; every clock their pins, FIFO ports and IRQ flags must be equal. So the ASIC's program memory timing is invisible.
//
// Assumed, as the loader (ProgramLoader, PioSlice) guarantees:
//  * the program and the settings are written only while the engine is stopped, and not in the clock just before it starts (the loader
//    writes the last word at least a byte time before it sets run): the SRAM port must read word 0 in that clock;
//  * the engine is stopped while rstN is low (run is a register of the loader, cleared by rstN);
//  * the side-set count is valid (up to 5, at least 1 when optional), as for the instruction set check: PioDecode reads bit
//    sideSetCount - 1 of a 5-bit field, so 6 or 7 (or 0 with the enable bit) is an out-of-range select, an X;
//  * the start: rstN low in the first clock, and the two copies power up alike (equal registers; the SRAM, whose words would be garbage
//    after power-up, starts equal to the flop memory).
//
// Proved without a bound (task prove, k-induction). The invariants: the two engines' registers are equal, the program memories are equal,
// and while the engine runs the SRAM's output register holds the word at the pc (after a stopped clock without a write, word 0).
`default_nettype none

module PioProgSramFormal #(
    parameter int FIFO_DEPTH = 2
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        enable,
    // program write port
    input  logic        progWrEn,
    input  logic [5:0]  progAddr,
    input  logic [15:0] progData,
    // settings (free, held while running)
    input  logic [5:0]  wrapBottom, wrapTop,
    input  logic [2:0]  sideSetCount,
    input  logic        sideSetOpt, sideSetPindirs, relativeJumps,
    input  logic [15:0] clkDivInt,
    input  logic [7:0]  clkDivFrac,
    input  logic [4:0]  inBase, outBase, setBase, sideBase, jmpPin,
    input  logic [5:0]  outCount,
    input  logic [2:0]  setCount,
    input  logic [31:0] pinsOutInit, pinsDirInit,
    input  logic        inShiftRight, outShiftRight, autoPush, autoPull,
    input  logic [4:0]  pushThresh, pullThresh,
    input  logic [1:0]  statusSel,
    input  logic [3:0]  statusN,
    input  logic        crcReflected, crcFeedIn, crcFeedOut,
    input  logic [31:0] crcPoly, crcInit, crcXorOut, crcResidue,
    // the world
    input  logic [31:0] pinsIn,
    input  logic        txWrEn,
    input  logic [31:0] txWrData,
    input  logic        rxRdEn,
    input  logic [7:0]  irqClear, irqExtSet, irqExtClr
);
    // ---------------------------------------------------------------- shared settings and write port
    WritePortIf #(.ADDR_W(6), .DATA_W(16)) prog ();
    assign prog.wrEn = progWrEn;  assign prog.addr = progAddr;  assign prog.data = progData;

    PioProgramCfgIf progCfg ();
    PioClockCfgIf   clkCfg ();
    PioPinCfgIf     pinCfg ();
    PioShiftCfgIf   shiftCfg ();
    assign progCfg.wrapBottom = wrapBottom;      assign progCfg.wrapTop        = wrapTop;
    assign progCfg.sideSetCount = sideSetCount;  assign progCfg.sideSetOpt     = sideSetOpt;
    assign progCfg.sideSetPindirs = sideSetPindirs;  assign progCfg.relativeJumps = relativeJumps;
    assign clkCfg.clkDivInt = clkDivInt;  assign clkCfg.clkDivFrac = clkDivFrac;
    assign pinCfg.inBase = inBase;    assign pinCfg.outBase = outBase;    assign pinCfg.outCount = outCount;
    assign pinCfg.setBase = setBase;  assign pinCfg.setCount = setCount;  assign pinCfg.sideBase = sideBase;
    assign pinCfg.jmpPin = jmpPin;    assign pinCfg.pinsOutInit = pinsOutInit;  assign pinCfg.pinsDirInit = pinsDirInit;
    assign pinCfg.padOeInvert = '0;
    assign shiftCfg.inShiftRight = inShiftRight;  assign shiftCfg.outShiftRight = outShiftRight;
    assign shiftCfg.autoPush = autoPush;          assign shiftCfg.autoPull = autoPull;
    assign shiftCfg.pushThresh = pushThresh;      assign shiftCfg.pullThresh = pullThresh;
    assign shiftCfg.statusSel = statusSel;        assign shiftCfg.statusN = statusN;
    assign shiftCfg.joinRx = 1'b0;                // the FIFOs as they are (the join is PioEngineTb's)
    assign shiftCfg.crcReflected = crcReflected;  assign shiftCfg.crcFeedIn = crcFeedIn;  assign shiftCfg.crcFeedOut = crcFeedOut;
    assign shiftCfg.crcPoly = crcPoly;  assign shiftCfg.crcInit = crcInit;  assign shiftCfg.crcXorOut = crcXorOut;
    assign shiftCfg.crcResidue = crcResidue;

    // ---------------------------------------------------------------- the two blocks
    PioPinsIf pinsR ();
    PioPinsIf pinsS ();
    TxPortIf  txR ();
    TxPortIf  txS ();
    RxPortIf  rxR ();
    RxPortIf  rxS ();
    assign pinsR.pinsIn = pinsIn;   assign pinsS.pinsIn = pinsIn;
    assign txR.wrEn = txWrEn;       assign txS.wrEn = txWrEn;
    assign txR.wrData = txWrData;   assign txS.wrData = txWrData;
    assign txR.commit = 1'b0;       assign txS.commit = 1'b0;      // not staged
    assign txR.drop   = 1'b0;       assign txS.drop   = 1'b0;
    assign rxR.rdEn = rxRdEn;       assign rxS.rdEn = rxRdEn;

    logic [7:0] irqFlagsR, irqFlagsS, irqSetR, irqSetS, irqClrR, irqClrS;
    PioBlock #(.SM_ID(0), .FIFO_DEPTH(FIFO_DEPTH), .PROG_SRAM(1'b0)) blockR (
        .clk, .rstN, .enable, .prog(prog), .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg),
        .pins(pinsR), .tx(txR), .rx(rxR), .irqFlags(irqFlagsR), .irqClear, .irqExtSet, .irqExtClr, .irqSet(irqSetR), .irqClr(irqClrR));
    PioBlock #(.SM_ID(0), .FIFO_DEPTH(FIFO_DEPTH), .PROG_SRAM(1'b1)) blockS (
        .clk, .rstN, .enable, .prog(prog), .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg),
        .pins(pinsS), .tx(txS), .rx(rxS), .irqFlags(irqFlagsS), .irqClear, .irqExtSet, .irqExtClr, .irqSet(irqSetS), .irqClr(irqClrS));

    // ---------------------------------------------------------------- assumptions
    logic pastValid = 1'b0;
    logic prevWrEn, prevEnable;
    logic [383:0] cfgNow, cfgPrev;      // every setting (291 bits, zero-extended), to hold them while running
    assign cfgNow = 384'({wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs, relativeJumps, clkDivInt, clkDivFrac,
                          inBase, outBase, setBase, sideBase, jmpPin, outCount, setCount, inShiftRight, outShiftRight, autoPush, autoPull,
                          pushThresh, pullThresh, statusSel, statusN, crcReflected, crcFeedIn, crcFeedOut,
                          crcPoly, crcInit, crcXorOut, crcResidue, pinsOutInit, pinsDirInit});
    always_ff @(posedge clk) begin
        pastValid  <= 1'b1;
        prevWrEn   <= progWrEn;
        prevEnable <= enable;
        cfgPrev    <= cfgNow;
    end

    always_comb begin
        if (!pastValid) begin
            assume (!rstN);
        end
        if (enable) assume (rstN && !progWrEn && !(prevWrEn && pastValid));
        if (enable && pastValid) assume (cfgNow == cfgPrev);
        assume (sideSetCount <= 3'd5 && (!sideSetOpt || sideSetCount != 0));
    end

    // ---------------------------------------------------------------- the blocks are indistinguishable
    always_comb begin
        if (pastValid) begin
            assert (pinsR.pinsOut == pinsS.pinsOut);
            assert (pinsR.pinsDir == pinsS.pinsDir);
            assert (txR.full == txS.full && txR.level == txS.level);
            assert (rxR.empty == rxS.empty && rxR.level == rxS.level);
            if (!rxR.empty) assert (rxR.rdData == rxS.rdData);
            assert (irqFlagsR == irqFlagsS && irqSetR == irqSetS && irqClrR == irqClrS);
        end
    end

    // ---------------------------------------------------------------- induction invariants
    // The two engines (the same RTL) hold equal registers; the program memories are equal; the SRAM's output register holds the word the
    // engine is about to execute. They are assumed in the first clock (the two copies power up alike: their registers are not all reset,
    // and the FIFO output registers and memories never are) and asserted in every later one.
    logic [15:0] sramOut;
    logic [5:0]  pc;
    assign sramOut = blockS.g.programRam.macro.i_SRAM_1P_behavioral.dr_r;
    assign pc      = blockR.engine.st.pc;

    localparam int N_EQ = 16;
    logic [N_EQ-1:0] eq;
    always_comb begin
        eq = '1;
        eq[0]  = blockR.engine.st == blockS.engine.st;
        eq[1]  = blockR.engine.divider.divCnt == blockS.engine.divider.divCnt && blockR.engine.divider.fracAcc == blockS.engine.divider.fracAcc
                 && blockR.engine.divider.divPeriod == blockS.engine.divider.divPeriod;
        eq[2]  = blockR.engine.sync.stage0 == blockS.engine.sync.stage0 && blockR.engine.sync.pinsSync == blockS.engine.sync.pinsSync;
        eq[3]  = pinsR.pinsOut == pinsS.pinsOut && pinsR.pinsDir == pinsS.pinsDir && irqFlagsR == irqFlagsS;
        eq[4]  = blockR.engine.txFifo.wrPtr == blockS.engine.txFifo.wrPtr && blockR.engine.txFifo.rdPtr == blockS.engine.txFifo.rdPtr
                 && blockR.engine.txFifo.level == blockS.engine.txFifo.level && blockR.engine.txFifo.bypass == blockS.engine.txFifo.bypass
                 && blockR.engine.txFifo.staged == blockS.engine.txFifo.staged;
        eq[5]  = blockR.engine.txFifo.memRd == blockS.engine.txFifo.memRd && blockR.engine.txFifo.bypassData == blockS.engine.txFifo.bypassData;
        eq[6]  = blockR.engine.rxFifo.wrPtr == blockS.engine.rxFifo.wrPtr && blockR.engine.rxFifo.rdPtr == blockS.engine.rxFifo.rdPtr
                 && blockR.engine.rxFifo.level == blockS.engine.rxFifo.level && blockR.engine.rxFifo.bypass == blockS.engine.rxFifo.bypass
                 && blockR.engine.rxFifo.staged == blockS.engine.rxFifo.staged;
        eq[7]  = blockR.engine.rxFifo.memRd == blockS.engine.rxFifo.memRd && blockR.engine.rxFifo.bypassData == blockS.engine.rxFifo.bypassData;
        for (int i = 0; i < FIFO_DEPTH; i++) begin
            if (blockS.engine.txFifo.g.mem[i] != blockR.engine.txFifo.g.mem[i]) eq[8] = 1'b0;
            if (blockS.engine.rxFifo.g.mem[i] != blockR.engine.rxFifo.g.mem[i]) eq[9] = 1'b0;
        end
        for (int i = 0; i < 64; i++)
            if (blockS.g.programRam.macro.i_SRAM_1P_behavioral.memory[i] != blockR.g.programRam.mem[i]) eq[10] = 1'b0;
        // the SRAM's output register: the word at the pc while running; word 0 after a clock that was stopped (the engine asks for word 0) and
        // without a write (which would take the port)
        if (enable && rstN) eq[11] = (sramOut == blockR.g.programRam.mem[pc]);
        if (!enable && !prevEnable && !prevWrEn) eq[12] = (sramOut == blockR.g.programRam.mem[0]);
    end
    always_comb begin
        if (!pastValid) assume (eq[10:0] == '1);
        else for (int i = 0; i < N_EQ; i++) assert (eq[i]);
    end

    // ---------------------------------------------------------------- reachability
    logic wentAway = 1'b0;                 // the pc has left word 0 in this run
    always_ff @(posedge clk) wentAway <= enable && rstN && (wentAway || pc != 6'd0);
    always_comb begin
        cover (pastValid && enable && pc == 6'd3);                          // the program runs past its first words
        cover (pastValid && enable && wentAway && pc == 6'd0 && blockR.engine.st.x != 0);     // and jumps back
    end
endmodule
