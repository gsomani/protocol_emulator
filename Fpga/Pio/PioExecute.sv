// Combinational core of a PIO state machine: given the current state, the
// instruction and the FIFO/pin status, computes the next state for one clock
// divider tick. All registers live in PioEngine; this module has none.
//
// Pin writes are not applied here: the engine gets write requests (pinWr/dirWr
// for OUT and MOV, setPinWr/setDirWr for SET, sideWr for side-set) and merges
// them into the pin vectors with PioPinUpdate.
`default_nettype none

module PioExecute #(
    parameter SM_ID = 0
) (
    input  logic        tick,
    input  logic [15:0] instr,

    // configuration
    input  logic [4:0]  wrapBottom, wrapTop,
    input  logic [2:0]  sideSetCount,
    input  logic        sideSetOpt,
    input  logic [4:0]  inBase, jmpPin,
    input  logic        inShiftRight, outShiftRight, autoPush, autoPull,
    input  logic [4:0]  pushThresh, pullThresh,
    input  logic        statusSel,
    input  logic [3:0]  statusN,

    // current state
    input  logic [4:0]  pc,
    input  logic [31:0] x, y, osr, isr,
    input  logic [5:0]  osrCount, isrCount,
    input  logic [4:0]  delayCnt,
    input  logic        execValid, irqWaitActive,
    input  logic [15:0] execInstr,
    input  logic [7:0]  irqFlags, irqClear,

    // pins and FIFO status
    input  logic [31:0] pinsSync,
    input  logic        txEmpty, rxFull,
    input  logic [31:0] txRdData,
    input  logic [3:0]  txLevel, rxLevel,

    // next state
    output logic [4:0]  nPc,
    output logic [31:0] nX, nY, nOsr, nIsr,
    output logic [5:0]  nOsrCount, nIsrCount,
    output logic [4:0]  nDelay,
    output logic        nExecValid, nIrqWait,
    output logic [15:0] nExecInstr,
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
    assign cur = execValid ? execInstr : instr;
    logic [2:0] opcode;
    assign opcode = cur[15:13];

    logic [4:0]  delayVal, sideRaw;
    logic        sideEn, pullNow;
    logic [5:0]  bitCnt, pushThr, pullThr, inCount, outCount;
    logic [31:0] movData, inIsr, outData, outOsr;
    PioOperands operands (
        .cur(cur), .sideSetCount(sideSetCount), .sideSetOpt(sideSetOpt), .inBase(inBase),
        .inShiftRight(inShiftRight), .outShiftRight(outShiftRight), .autoPull(autoPull),
        .pushThresh(pushThresh), .pullThresh(pullThresh), .statusSel(statusSel), .statusN(statusN),
        .x(x), .y(y), .osr(osr), .isr(isr), .osrCount(osrCount), .isrCount(isrCount),
        .pinsSync(pinsSync), .txRdData(txRdData), .txLevel(txLevel), .rxLevel(rxLevel),
        .delayVal(delayVal), .sideRaw(sideRaw), .sideEn(sideEn), .sideBitsN(sideCount),
        .bitCnt(bitCnt), .pushThr(pushThr), .pullThr(pullThr),
        .movData(movData), .inIsr(inIsr), .inCount(inCount), .pullNow(pullNow),
        .outData(outData), .outOsr(outOsr), .outCount(outCount)
    );

    assign setData  = cur[4:0];
    assign sideData = sideRaw;
    // side-set applies on the first cycle of an instruction, even while it stalls
    assign sideWr   = tick && (delayCnt == 5'd0) && sideEn && !execValid;

    // ---------------------------------------------------------------- next state
    logic       stall, jumpTaken, cond;
    logic [4:0] jumpTarget;
    logic [2:0] flag;

    always_comb begin
        nPc = pc;  nX = x;  nY = y;  nOsr = osr;  nIsr = isr;
        nOsrCount = osrCount;  nIsrCount = isrCount;
        nDelay = delayCnt;  nExecValid = execValid;  nExecInstr = execInstr;
        nIrqWait = irqWaitActive;
        nIrq = irqFlags & ~irqClear;
        txPop = 1'b0;  rxPush = 1'b0;  rxPushData = isr;
        pinWr = 1'b0;  dirWr = 1'b0;  setPinWr = 1'b0;  setDirWr = 1'b0;
        pinData = 32'd0;  dirData = 32'd0;
        stall = 1'b0;  jumpTaken = 1'b0;  jumpTarget = 5'd0;
        cond = 1'b0;  flag = 3'd0;

        if (tick) begin
            if (delayCnt != 5'd0) begin
                nDelay = delayCnt - 5'd1;
            end else begin
                case (opcode)
                // ---------------------------------------------------- JMP
                3'b000: begin
                    case (cur[7:5])
                        3'b000: cond = 1'b1;
                        3'b001: cond = (x == 32'd0);
                        3'b010: begin cond = (x != 32'd0); nX = x - 32'd1; end
                        3'b011: cond = (y == 32'd0);
                        3'b100: begin cond = (y != 32'd0); nY = y - 32'd1; end
                        3'b101: cond = (x != y);
                        3'b110: cond = pinsSync[jmpPin];
                        3'b111: cond = (osrCount < pullThr);
                    endcase
                    if (cond) begin jumpTaken = 1'b1; jumpTarget = cur[4:0]; end
                end
                // ---------------------------------------------------- WAIT
                3'b001: begin
                    flag = irqIndex(cur[4:0]);
                    case (cur[6:5])
                        2'b00: cond = (pinsSync[cur[4:0]] == cur[7]);
                        2'b01: cond = (pinsSync[inBase + cur[4:0]] == cur[7]);
                        2'b10: begin
                            cond = (irqFlags[flag] == cur[7]);
                            if (cond && cur[7]) nIrq[flag] = 1'b0;   // waiting for 1 clears it
                        end
                        2'b11: cond = (pinsSync[jmpPin + {3'd0, cur[1:0]}] == cur[7]);
                    endcase
                    stall = !cond;
                end
                // ---------------------------------------------------- IN
                3'b010: begin
                    nIsr = inIsr;  nIsrCount = inCount;
                    if (autoPush && inCount >= pushThr) begin
                        if (rxFull) stall = 1'b1;
                        else begin
                            rxPush = 1'b1;  rxPushData = inIsr;
                            nIsr = 32'd0;   nIsrCount = 6'd0;
                        end
                    end
                end
                // ---------------------------------------------------- OUT
                3'b011: begin
                    if (pullNow && txEmpty) begin
                        stall = 1'b1;
                    end else begin
                        txPop = pullNow;
                        nOsr = outOsr;  nOsrCount = outCount;
                        case (cur[7:5])
                            3'b000: begin pinWr = 1'b1; pinData = outData; end
                            3'b001: nX = outData;
                            3'b010: nY = outData;
                            3'b100: begin dirWr = 1'b1; dirData = outData; end
                            3'b101: begin jumpTaken = 1'b1; jumpTarget = outData[4:0]; end
                            3'b110: begin nIsr = outData; nIsrCount = bitCnt; end
                            3'b111: begin nExecValid = 1'b1; nExecInstr = outData[15:0]; end
                            default: ;
                        endcase
                    end
                end
                // ---------------------------------------------------- PUSH / PULL
                3'b100: begin
                    if (!cur[7]) begin // PUSH
                        if (cur[6] && isrCount < pushThr) begin
                            // IfFull and threshold not reached: no-op
                        end else if (rxFull && cur[5]) begin
                            stall = 1'b1;
                        end else begin
                            if (!rxFull) begin rxPush = 1'b1; rxPushData = isr; end
                            nIsr = 32'd0;  nIsrCount = 6'd0;
                        end
                    end else begin     // PULL
                        if (cur[6] && osrCount < pullThr) begin
                            // IfEmpty and not empty: no-op
                        end else if (txEmpty && cur[5]) begin
                            stall = 1'b1;
                        end else begin
                            nOsr = txEmpty ? x : txRdData;   // non-blocking pull on empty copies X
                            txPop = !txEmpty;
                            nOsrCount = 6'd0;
                        end
                    end
                end
                // ---------------------------------------------------- MOV
                3'b101: begin
                    case (cur[7:5])
                        3'b000: begin pinWr = 1'b1; pinData = movData; end
                        3'b001: nX = movData;
                        3'b010: nY = movData;
                        3'b011: begin dirWr = 1'b1; dirData = movData; end
                        3'b100: begin nExecValid = 1'b1; nExecInstr = movData[15:0]; end
                        3'b101: begin jumpTaken = 1'b1; jumpTarget = movData[4:0]; end
                        3'b110: begin nIsr = movData; nIsrCount = 6'd0; end
                        3'b111: begin nOsr = movData; nOsrCount = 6'd0; end
                    endcase
                end
                // ---------------------------------------------------- IRQ
                3'b110: begin
                    flag = irqIndex(cur[4:0]);
                    if (cur[6]) begin                 // clear
                        nIrq[flag] = 1'b0;
                    end else if (irqWaitActive) begin // already set; wait for it to clear
                        if (irqFlags[flag]) stall = 1'b1;
                        else nIrqWait = 1'b0;
                    end else begin
                        nIrq[flag] = 1'b1;
                        if (cur[5]) begin nIrqWait = 1'b1; stall = 1'b1; end
                    end
                end
                // ---------------------------------------------------- SET
                3'b111: begin
                    case (cur[7:5])
                        3'b000: setPinWr = 1'b1;
                        3'b001: nX = {27'd0, cur[4:0]};
                        3'b010: nY = {27'd0, cur[4:0]};
                        3'b100: setDirWr = 1'b1;
                        default: ;
                    endcase
                end
                endcase

                if (!stall) begin
                    nDelay = execValid ? 5'd0 : delayVal;
                    if (execValid) nExecValid = 1'b0;
                    if (jumpTaken)        nPc = jumpTarget;
                    else if (!execValid)  nPc = (pc == wrapTop) ? wrapBottom : pc + 5'd1;
                end
            end
        end
    end
endmodule
