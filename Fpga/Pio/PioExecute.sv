// Combinational core of a PIO state machine: given the current state, the
// instruction and the FIFO/pin status, computes the next state for one clock
// divider tick. All registers live in PioEngine; this module has none.
//
// Pin writes are not applied here: the engine gets write requests (a PinWriteIf each
// for the levels and the directions: OUT/MOV, SET and side-set) and merges
// them into the pin vectors with PioPinUpdate.
`default_nettype none

module PioExecute
    import PioStatePkg::*, PioIsaPkg::*;
#(
    parameter SM_ID = 0
) (
    input  logic        tick,
    input  logic [15:0] instr,

    PioProgramCfgIf.user progCfg,
    PioPinCfgIf.user     pinCfg,
    PioShiftCfgIf.user   shiftCfg,

    // current state and the next one
    input  pioState_t   st,
    output pioState_t   nst,
    input  logic [7:0]  irqFlags,

    // pins and FIFO status
    input  logic [31:0] pinsSync,
    input  logic        txEmpty, rxFull,
    input  logic [31:0] txRdData,
    input  logic [9:0]  txLevel, rxLevel,

    // what this instruction does to the IRQ flags this cycle: flags to set and flags to clear (PioEngine applies them, together with the
    // CPU's clear and what another engine sharing the flags did)
    output logic [7:0]  irqSet, irqClr,

    // FIFO strobes
    output logic        txPop, rxPush,
    output logic [31:0] rxPushData,

    // pin write requests: one set for the output levels, one for the directions
    PinWriteIf.requester levelReq,
    PinWriteIf.requester dirReq
);
    // IRQ/WAIT flag number: bit 4 = relative (add SM_ID to the low 2 bits)
    /* verilator lint_off UNUSEDSIGNAL */  // idx[3] is reserved in the IRQ/WAIT index field
    function automatic logic [2:0] irqIndex(input logic [4:0] idx);
        irqIndex = idx[4] ? {idx[2], idx[1:0] + SM_ID[1:0]} : idx[2:0];
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */

    // ---------------------------------------------------------------- operands
    logic [15:0] cur;
    assign cur = st.execValid ? st.execInstr : instr;
    opcode_t opcode;
    assign opcode = opcode_t'(cur[15:13]);

    logic [4:0]  delayVal, sideRaw;
    logic [2:0]  sideCount;
    logic        sideEn, pullNow;
    logic [5:0]  bitCnt, pushThr, pullThr, inCount, outCount;
    logic [31:0] movData, srcData, inIsr, outData, outOsr;
    PioOperands operands (
        .cur(cur), .progCfg(progCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg),
        .x(st.x), .y(st.y), .osr(st.osr), .isr(st.isr), .crc(st.crc), .osrCount(st.osrCount), .isrCount(st.isrCount),
        .pinsSync(pinsSync), .txRdData(txRdData), .txLevel(txLevel), .rxLevel(rxLevel),
        .delayVal(delayVal), .sideRaw(sideRaw), .sideEn(sideEn), .sideBitsN(sideCount),
        .bitCnt(bitCnt), .pushThr(pushThr), .pullThr(pullThr),
        .movData(movData), .srcData(srcData), .inIsr(inIsr), .inCount(inCount), .pullNow(pullNow),
        .outData(outData), .outOsr(outOsr), .outCount(outCount)
    );

    // ---------------------------------------------------------------- CRC unit
    // The bits an IN or an OUT shifts are folded into the register (PioCrc) while the unit is on and the direction is fed; an IN whose source is the CRC
    // itself does not feed it. The update is only used when the instruction really executes (not while it stalls), see below.
    logic        isIn, isOut, crcFeeds;
    logic [31:0] crcNext;
    assign isIn     = (opcode == OP_IN);
    assign isOut    = (opcode == OP_OUT);
    assign crcFeeds = st.crcOn && ((isIn && shiftCfg.crcFeedIn && srcSel_t'(cur[7:5]) != SRC_CRC) || (isOut && shiftCfg.crcFeedOut));
    PioCrc crcUnit (
        .crc(st.crc), .data(isIn ? srcData : outData), .count(bitCnt), .shiftRight(isIn ? shiftCfg.inShiftRight : shiftCfg.outShiftRight),
        .poly(shiftCfg.crcPoly), .next(crcNext));

    assign levelReq.setData  = cur[4:0];
    assign dirReq.setData    = cur[4:0];
    assign levelReq.sideData = sideRaw;
    assign dirReq.sideData   = sideRaw;
    assign levelReq.sideCount = sideCount;
    assign dirReq.sideCount   = sideCount;
    // side-set applies on the first cycle of an instruction, even while it stalls
    logic sideWr;
    assign sideWr = tick && (st.delayCnt == 0) && sideEn;
    assign levelReq.sideEn = sideWr && !progCfg.sideSetPindirs;     // side-set goes to the levels or the directions
    assign dirReq.sideEn   = sideWr &&  progCfg.sideSetPindirs;

    // ---------------------------------------------------------------- next state
    logic       stall, jumpTaken, cond, execIssue;
    logic [PROG_ADDR_BITS-1:0] jumpTarget;

    // Where a JMP goes. Absolute (as on silicon): the 5-bit field, so the first 32 words. Relative (progCfg.relativeJumps): a signed offset from the
    // address of the JMP itself (st.pc; for an EXEC'd JMP that is the address of the next instruction to fetch), modulo the size of the memory.
    // OUT PC and MOV PC take a full-width address in relative mode and the low 5 bits in absolute mode, as on silicon.
    logic [PROG_ADDR_BITS-1:0] jmpTarget;
    assign jmpTarget = progCfg.relativeJumps ? st.pc + {{(PROG_ADDR_BITS - 5){cur[4]}}, cur[4:0]} : PROG_ADDR_BITS'(cur[4:0]);
    logic [2:0] flag;

    always_comb begin
        nst = st;
        irqSet = 0;  irqClr = 0;
        txPop = 1'b0;  rxPush = 1'b0;  rxPushData = st.isr;
        levelReq.outEn = 1'b0;  dirReq.outEn = 1'b0;  levelReq.setEn = 1'b0;  dirReq.setEn = 1'b0;
        levelReq.outData = 0;  dirReq.outData = 0;
        stall = 1'b0;  jumpTaken = 1'b0;  jumpTarget = 0;  execIssue = 1'b0;
        cond = 1'b0;  flag = 0;

        if (tick) begin
            if (st.delayCnt != 0) begin
                nst.delayCnt = st.delayCnt - 1;
            end else begin
                case (opcode)
                // ---------------------------------------------------- JMP
                OP_JMP: begin
                    case (jmpCond_t'(cur[7:5]))
                        JMP_ALWAYS: cond = 1'b1;
                        JMP_X_ZERO: cond = (st.x == 0);
                        JMP_X_DEC: begin cond = (st.x != 0); nst.x = st.x - 1; end
                        JMP_Y_ZERO: cond = (st.y == 0);
                        JMP_Y_DEC: begin cond = (st.y != 0); nst.y = st.y - 1; end
                        JMP_X_NE_Y: cond = (st.x != st.y);
                        JMP_PIN: cond = pinsSync[pinCfg.jmpPin];
                        JMP_NOT_OSRE: cond = (st.osrCount < pullThr);
                    endcase
                    if (cond) begin jumpTaken = 1'b1; jumpTarget = jmpTarget; end
                end
                // ---------------------------------------------------- WAIT
                OP_WAIT: begin
                    flag = irqIndex(cur[4:0]);
                    case (waitSrc_t'(cur[6:5]))
                        WAIT_GPIO: cond = (pinsSync[cur[4:0]] == cur[7]);
                        WAIT_PIN: cond = (pinsSync[pinCfg.inBase + cur[4:0]] == cur[7]);
                        WAIT_IRQ: begin
                            cond = (irqFlags[flag] == cur[7]);
                            if (cond && cur[7]) irqClr[flag] = 1'b1;   // waiting for 1 clears it
                        end
                        WAIT_JMPPIN: cond = (pinsSync[pinCfg.jmpPin + {3'(0), cur[1:0]}] == cur[7]);
                    endcase
                    stall = !cond;
                end
                // ---------------------------------------------------- IN
                OP_IN: begin
                    nst.isr = inIsr;  nst.isrCount = inCount;
                    if (shiftCfg.autoPush && inCount >= pushThr) begin
                        if (rxFull) stall = 1'b1;
                        else begin
                            rxPush = 1'b1;  rxPushData = inIsr;
                            nst.isr = 0;   nst.isrCount = 0;
                        end
                    end
                end
                // ---------------------------------------------------- OUT
                OP_OUT: begin
                    if (pullNow && txEmpty) begin
                        stall = 1'b1;
                    end else begin
                        txPop = pullNow;
                        nst.osr = outOsr;  nst.osrCount = outCount;
                        case (outDest_t'(cur[7:5]))
                            OUT_PINS: begin levelReq.outEn = 1'b1; levelReq.outData = outData; end
                            OUT_X: nst.x = outData;
                            OUT_Y: nst.y = outData;
                            OUT_PINDIRS: begin dirReq.outEn = 1'b1; dirReq.outData = outData; end
                            OUT_PC: begin jumpTaken = 1'b1; jumpTarget = progCfg.relativeJumps ? outData[PROG_ADDR_BITS-1:0] : PROG_ADDR_BITS'(outData[4:0]); end
                            OUT_ISR: begin nst.isr = outData; nst.isrCount = bitCnt; end
                            OUT_EXEC: begin execIssue = 1'b1; nst.execValid = 1'b1; nst.execInstr = outData[15:0]; end
                            default: ;
                        endcase
                    end
                end
                // ---------------------------------------------------- PUSH / PULL
                OP_PUSH_PULL: begin
                    if (!cur[7]) begin // PUSH
                        if (cur[6] && st.isrCount < pushThr) begin
                            // IfFull and threshold not reached: no-op
                        end else if (rxFull && cur[5]) begin
                            stall = 1'b1;
                        end else begin
                            if (!rxFull) begin rxPush = 1'b1; rxPushData = st.isr; end
                            nst.isr = 0;  nst.isrCount = 0;
                        end
                    end else begin     // PULL
                        if (cur[6] && st.osrCount < pullThr) begin
                            // IfEmpty and not empty: no-op
                        end else if (txEmpty && cur[5]) begin
                            stall = 1'b1;
                        end else begin
                            nst.osr = txEmpty ? st.x : txRdData;   // non-blocking pull on empty copies X
                            txPop = !txEmpty;
                            nst.osrCount = 0;
                        end
                    end
                end
                // ---------------------------------------------------- MOV
                OP_MOV: begin
                    case (movDest_t'(cur[7:5]))
                        MOV_PINS: begin levelReq.outEn = 1'b1; levelReq.outData = movData; end
                        MOV_X: nst.x = movData;
                        MOV_Y: nst.y = movData;
                        MOV_PINDIRS: begin dirReq.outEn = 1'b1; dirReq.outData = movData; end
                        MOV_EXEC: begin execIssue = 1'b1; nst.execValid = 1'b1; nst.execInstr = movData[15:0]; end
                        MOV_PC: begin jumpTaken = 1'b1; jumpTarget = progCfg.relativeJumps ? movData[PROG_ADDR_BITS-1:0] : PROG_ADDR_BITS'(movData[4:0]); end
                        MOV_ISR: begin nst.isr = movData; if (movOp_t'(cur[4:3]) != MOV_OP_XOR) nst.isrCount = 0; end
                        MOV_OSR: begin nst.osr = movData; if (movOp_t'(cur[4:3]) != MOV_OP_XOR) nst.osrCount = 0; end
                    endcase
                end
                // ---------------------------------------------------- IRQ
                OP_IRQ: begin
                    flag = irqIndex(cur[4:0]);
                    if (cur[6]) begin                 // clear
                        irqClr[flag] = 1'b1;
                    end else if (st.irqWaitActive) begin // already set; wait for it to clear
                        if (irqFlags[flag]) stall = 1'b1;
                        else nst.irqWaitActive = 1'b0;
                    end else begin
                        irqSet[flag] = 1'b1;
                        if (cur[5]) begin nst.irqWaitActive = 1'b1; stall = 1'b1; end
                    end
                end
                // ---------------------------------------------------- SET
                OP_SET: begin
                    case (setDest_t'(cur[7:5]))
                        SET_PINS: levelReq.setEn = 1'b1;
                        SET_X: nst.x = {27'(0), cur[4:0]};
                        SET_Y: nst.y = {27'(0), cur[4:0]};
                        SET_PINDIRS: dirReq.setEn = 1'b1;
                        SET_CRC: begin nst.crcOn = cur[1]; if (cur[0]) nst.crc = shiftCfg.crcInit; end
                        default: ;
                    endcase
                end
                endcase

                // a stalled autopush IN does not shift: the retry shifts once, when the push can happen
                // (written as one override after the case: much smaller than inside the IN branch)
                if (stall && opcode == OP_IN) begin
                    nst.isr = st.isr;  nst.isrCount = st.isrCount;
                end
                if (!stall) begin
                    if (crcFeeds) nst.crc = crcNext;
                    nst.delayCnt = execIssue ? 5'd0 : delayVal;   // as on silicon: an OUT/MOV EXEC's own delay is ignored, the executee's counts
                    nst.execValid = execIssue;                     // an EXEC'd instruction is used up, unless it is an EXEC itself
                    if (jumpTaken)        nst.pc = jumpTarget;
                    else if (!st.execValid)  nst.pc = (st.pc == progCfg.wrapTop) ? progCfg.wrapBottom : st.pc + 1;
                end
            end
        end
    end
endmodule
