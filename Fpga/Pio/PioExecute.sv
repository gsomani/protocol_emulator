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
    input  logic [7:0]  irqFlags, irqClear,

    // pins and FIFO status
    input  logic [31:0] pinsSync,
    input  logic        txEmpty, rxFull,
    input  logic [31:0] txRdData,
    input  logic [9:0]  txLevel, rxLevel,

    output logic [7:0]  nIrq,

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
    logic [31:0] movData, inIsr, outData, outOsr;
    PioOperands operands (
        .cur(cur), .progCfg(progCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg),
        .x(st.x), .y(st.y), .osr(st.osr), .isr(st.isr), .osrCount(st.osrCount), .isrCount(st.isrCount),
        .pinsSync(pinsSync), .txRdData(txRdData), .txLevel(txLevel), .rxLevel(rxLevel),
        .delayVal(delayVal), .sideRaw(sideRaw), .sideEn(sideEn), .sideBitsN(sideCount),
        .bitCnt(bitCnt), .pushThr(pushThr), .pullThr(pullThr),
        .movData(movData), .inIsr(inIsr), .inCount(inCount), .pullNow(pullNow),
        .outData(outData), .outOsr(outOsr), .outCount(outCount)
    );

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
    logic       stall, jumpTaken, cond;
    logic [PROG_ADDR_BITS-1:0] jumpTarget;

    // Where a JMP goes. Absolute (as on silicon): the 5-bit field, so the first 32 words. Relative (progCfg.relativeJumps): a signed offset from the
    // address of the JMP itself (st.pc; for an EXEC'd JMP that is the address of the next instruction to fetch), modulo the size of the memory.
    // OUT PC and MOV PC take a full-width address in relative mode and the low 5 bits in absolute mode, as on silicon.
    logic [PROG_ADDR_BITS-1:0] jmpTarget;
    assign jmpTarget = progCfg.relativeJumps ? st.pc + {{(PROG_ADDR_BITS - 5){cur[4]}}, cur[4:0]} : PROG_ADDR_BITS'(cur[4:0]);
    logic [2:0] flag;

    always_comb begin
        nst = st;
        nIrq = irqFlags & ~irqClear;
        txPop = 1'b0;  rxPush = 1'b0;  rxPushData = st.isr;
        levelReq.outEn = 1'b0;  dirReq.outEn = 1'b0;  levelReq.setEn = 1'b0;  dirReq.setEn = 1'b0;
        levelReq.outData = 0;  dirReq.outData = 0;
        stall = 1'b0;  jumpTaken = 1'b0;  jumpTarget = 0;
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
                            if (cond && cur[7]) nIrq[flag] = 1'b0;   // waiting for 1 clears it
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
                            OUT_EXEC: begin nst.execValid = 1'b1; nst.execInstr = outData[15:0]; end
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
                        MOV_EXEC: begin nst.execValid = 1'b1; nst.execInstr = movData[15:0]; end
                        MOV_PC: begin jumpTaken = 1'b1; jumpTarget = progCfg.relativeJumps ? movData[PROG_ADDR_BITS-1:0] : PROG_ADDR_BITS'(movData[4:0]); end
                        MOV_ISR: begin nst.isr = movData; nst.isrCount = 0; end
                        MOV_OSR: begin nst.osr = movData; nst.osrCount = 0; end
                    endcase
                end
                // ---------------------------------------------------- IRQ
                OP_IRQ: begin
                    flag = irqIndex(cur[4:0]);
                    if (cur[6]) begin                 // clear
                        nIrq[flag] = 1'b0;
                    end else if (st.irqWaitActive) begin // already set; wait for it to clear
                        if (irqFlags[flag]) stall = 1'b1;
                        else nst.irqWaitActive = 1'b0;
                    end else begin
                        nIrq[flag] = 1'b1;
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
                    nst.delayCnt = delayVal;
                    if (st.execValid) nst.execValid = 1'b0;
                    if (jumpTaken)        nst.pc = jumpTarget;
                    else if (!st.execValid)  nst.pc = (st.pc == progCfg.wrapTop) ? progCfg.wrapBottom : st.pc + 1;
                end
            end
        end
    end
endmodule
