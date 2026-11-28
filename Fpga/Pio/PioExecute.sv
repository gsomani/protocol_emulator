// Combinational core of a PIO state machine: given the current state, the
// instruction and the FIFO/pin status, computes the next state for one clock
// divider tick. All registers live in PioEngine; this module has none.
//
// Pin writes are not applied here: the engine gets write requests (pinWr/dirWr
// for OUT and MOV, setPinWr/setDirWr for SET, sideWr for side-set) and merges
// them into the pin vectors with PioPinUpdate.
`default_nettype none

module PioExecute
    import PioStatePkg::*;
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
    input  logic [3:0]  txLevel, rxLevel,

    output logic [7:0]  nIrq,

    // FIFO strobes
    output logic        txPop, rxPush,
    output logic [31:0] rxPushData,

    // pin write requests
    output logic        pinWr, dirWr, setPinWr, setDirWr,
    output logic [31:0] pinData, dirData,
    output logic [4:0]  setData,
    output logic        sideWr,
    output logic [4:0]  sideData,
    output logic [2:0]  sideCount
);
    // IRQ/WAIT flag number: bit 4 = relative (add SM_ID to the low 2 bits)
    function automatic logic [2:0] irqIndex(input logic [4:0] idx);
        irqIndex = idx[4] ? {idx[2], idx[1:0] + SM_ID[1:0]} : idx[2:0];
    endfunction

    // ---------------------------------------------------------------- operands
    logic [15:0] cur;
    assign cur = st.execValid ? st.execInstr : instr;
    logic [2:0] opcode;
    assign opcode = cur[15:13];

    logic [4:0]  delayVal, sideRaw;
    logic        sideEn, pullNow;
    logic [5:0]  bitCnt, pushThr, pullThr, inCount, outCount;
    logic [31:0] movData, inIsr, outData, outOsr;
    PioOperands operands (
        .cur(cur), .sideSetCount(progCfg.sideSetCount), .sideSetOpt(progCfg.sideSetOpt), .inBase(pinCfg.inBase),
        .inShiftRight(shiftCfg.inShiftRight), .outShiftRight(shiftCfg.outShiftRight), .autoPull(shiftCfg.autoPull),
        .pushThresh(shiftCfg.pushThresh), .pullThresh(shiftCfg.pullThresh), .statusSel(shiftCfg.statusSel), .statusN(shiftCfg.statusN),
        .x(st.x), .y(st.y), .osr(st.osr), .isr(st.isr), .osrCount(st.osrCount), .isrCount(st.isrCount),
        .pinsSync(pinsSync), .txRdData(txRdData), .txLevel(txLevel), .rxLevel(rxLevel),
        .delayVal(delayVal), .sideRaw(sideRaw), .sideEn(sideEn), .sideBitsN(sideCount),
        .bitCnt(bitCnt), .pushThr(pushThr), .pullThr(pullThr),
        .movData(movData), .inIsr(inIsr), .inCount(inCount), .pullNow(pullNow),
        .outData(outData), .outOsr(outOsr), .outCount(outCount)
    );

    assign setData  = cur[4:0];
    assign sideData = sideRaw;
    // side-set applies on the first cycle of an instruction, even while it stalls
    assign sideWr   = tick && (st.delayCnt == 0) && sideEn;

    // ---------------------------------------------------------------- next state
    logic       stall, jumpTaken, cond;
    logic [4:0] jumpTarget;
    logic [2:0] flag;

    always_comb begin
        nst = st;
        nIrq = irqFlags & ~irqClear;
        txPop = 1'b0;  rxPush = 1'b0;  rxPushData = st.isr;
        pinWr = 1'b0;  dirWr = 1'b0;  setPinWr = 1'b0;  setDirWr = 1'b0;
        pinData = 0;  dirData = 0;
        stall = 1'b0;  jumpTaken = 1'b0;  jumpTarget = 0;
        cond = 1'b0;  flag = 0;

        if (tick) begin
            if (st.delayCnt != 0) begin
                nst.delayCnt = st.delayCnt - 5'd1;
            end else begin
                case (opcode)
                // ---------------------------------------------------- JMP
                3'b000: begin
                    case (cur[7:5])
                        3'b000: cond = 1'b1;
                        3'b001: cond = (st.x == 0);
                        3'b010: begin cond = (st.x != 32'd0); nst.x = st.x - 32'd1; end
                        3'b011: cond = (st.y == 0);
                        3'b100: begin cond = (st.y != 32'd0); nst.y = st.y - 32'd1; end
                        3'b101: cond = (st.x != st.y);
                        3'b110: cond = pinsSync[pinCfg.jmpPin];
                        3'b111: cond = (st.osrCount < pullThr);
                    endcase
                    if (cond) begin jumpTaken = 1'b1; jumpTarget = cur[4:0]; end
                end
                // ---------------------------------------------------- WAIT
                3'b001: begin
                    flag = irqIndex(cur[4:0]);
                    case (cur[6:5])
                        2'b00: cond = (pinsSync[cur[4:0]] == cur[7]);
                        2'b01: cond = (pinsSync[pinCfg.inBase + cur[4:0]] == cur[7]);
                        2'b10: begin
                            cond = (irqFlags[flag] == cur[7]);
                            if (cond && cur[7]) nIrq[flag] = 1'b0;   // waiting for 1 clears it
                        end
                        2'b11: cond = (pinsSync[pinCfg.jmpPin + {3'd0, cur[1:0]}] == cur[7]);
                    endcase
                    stall = !cond;
                end
                // ---------------------------------------------------- IN
                3'b010: begin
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
                3'b011: begin
                    if (pullNow && txEmpty) begin
                        stall = 1'b1;
                    end else begin
                        txPop = pullNow;
                        nst.osr = outOsr;  nst.osrCount = outCount;
                        case (cur[7:5])
                            3'b000: begin pinWr = 1'b1; pinData = outData; end
                            3'b001: nst.x = outData;
                            3'b010: nst.y = outData;
                            3'b100: begin dirWr = 1'b1; dirData = outData; end
                            3'b101: begin jumpTaken = 1'b1; jumpTarget = outData[4:0]; end
                            3'b110: begin nst.isr = outData; nst.isrCount = bitCnt; end
                            3'b111: begin nst.execValid = 1'b1; nst.execInstr = outData[15:0]; end
                            default: ;
                        endcase
                    end
                end
                // ---------------------------------------------------- PUSH / PULL
                3'b100: begin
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
                3'b101: begin
                    case (cur[7:5])
                        3'b000: begin pinWr = 1'b1; pinData = movData; end
                        3'b001: nst.x = movData;
                        3'b010: nst.y = movData;
                        3'b011: begin dirWr = 1'b1; dirData = movData; end
                        3'b100: begin nst.execValid = 1'b1; nst.execInstr = movData[15:0]; end
                        3'b101: begin jumpTaken = 1'b1; jumpTarget = movData[4:0]; end
                        3'b110: begin nst.isr = movData; nst.isrCount = 0; end
                        3'b111: begin nst.osr = movData; nst.osrCount = 0; end
                    endcase
                end
                // ---------------------------------------------------- IRQ
                3'b110: begin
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
                3'b111: begin
                    case (cur[7:5])
                        3'b000: setPinWr = 1'b1;
                        3'b001: nst.x = {27'd0, cur[4:0]};
                        3'b010: nst.y = {27'd0, cur[4:0]};
                        3'b100: setDirWr = 1'b1;
                        default: ;
                    endcase
                end
                endcase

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
