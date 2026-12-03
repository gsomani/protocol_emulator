// Operand preparation for PioExecute: instruction field decode, the IN/MOV
// source mux, the MOV transform and the IN/OUT shift results (with the
// autopull decision for OUT). Purely combinational.
`default_nettype none

module PioOperands
    import PioIsaPkg::*;
(
    input  logic [15:0] cur,
    // configuration
    PioProgramCfgIf.user progCfg,
    PioPinCfgIf.user     pinCfg,
    PioShiftCfgIf.user   shiftCfg,
    // state
    input  logic [31:0] x, y, osr, isr, crc,
    input  logic [5:0]  osrCount, isrCount,
    input  logic [31:0] pinsSync, txRdData,
    input  logic [9:0]  txLevel, rxLevel,
    // decoded fields
    output logic [4:0]  delayVal, sideRaw,
    output logic        sideEn,
    output logic [2:0]  sideBitsN,
    output logic [5:0]  bitCnt, pushThr, pullThr,
    // MOV result and IN/OUT shift results
    output logic [31:0] movData,
    output logic [31:0] srcData,      // the value of the IN / MOV source (what an IN shifts in)
    output logic [31:0] inIsr,
    output logic [5:0]  inCount,
    output logic        pullNow,      // OUT needs an autopull first
    output logic [31:0] outData, outOsr,
    output logic [5:0]  outCount
);
    // rotate right by n as five mux stages (log depth)
    function automatic logic [31:0] rotr32(input logic [31:0] v, input logic [4:0] n);
        logic [31:0] t;
        begin
            t = v;
            if (n[0]) t = {t[0],     t[31:1]};
            if (n[1]) t = {t[1:0],   t[31:2]};
            if (n[2]) t = {t[3:0],   t[31:4]};
            if (n[3]) t = {t[7:0],   t[31:8]};
            if (n[4]) t = {t[15:0],  t[31:16]};
            rotr32 = t;
        end
    endfunction

    function automatic logic [31:0] bitReverse(input logic [31:0] v);
        integer k;
        begin
            for (k = 0; k < 32; k = k + 1) bitReverse[k] = v[31 - k];
        end
    endfunction

    PioDecode decode (
        .cur(cur), .progCfg(progCfg), .shiftCfg(shiftCfg),
        .delayVal(delayVal), .sideRaw(sideRaw), .sideEn(sideEn), .sideBitsN(sideBitsN),
        .bitCnt(bitCnt), .pushThr(pushThr), .pullThr(pullThr)
    );

    // ---------------------------------------------------------------- IN / MOV source
    logic isIn;
    assign isIn = (opcode_t'(cur[15:13]) == OP_IN);
    logic [31:0] pinsRot;
    assign pinsRot = rotr32(pinsSync, pinCfg.inBase);
    // the CRC unit (the register and the settings are in its domain, see PioCrc): the value `mov x, crc` reads, and whether the register is at the residue (status mode 2:
    // `CRC good`). A reflected CRC's register is read bit-reversed, which makes it the natural, right-aligned number; an MSB-first one is read as it is, left-aligned.
    logic [31:0] crcValue;
    logic        crcGood;
    assign crcValue = shiftCfg.crcReflected ? bitReverse(crc ^ shiftCfg.crcXorOut) : (crc ^ shiftCfg.crcXorOut);
    assign crcGood  = (crc ^ shiftCfg.crcResidue) == 0;
    logic statusLow;
    always_comb begin
        case (shiftCfg.statusSel)
            2'd1:    statusLow = {22'(0), rxLevel} < {28'(0), shiftCfg.statusN};
            2'd2:    statusLow = crcGood;
            default: statusLow = {22'(0), txLevel} < {28'(0), shiftCfg.statusN};
        endcase
    end
    logic [31:0] statusVal;
    assign statusVal = statusLow ? 32'hFFFF_FFFF : 0;

    logic [31:0] srcVal;
    PioSourceMux srcMux (
        .sel(srcSel_t'(isIn ? cur[7:5] : cur[2:0])), .pins(pinsRot), .x(x), .y(y), .isr(isr), .osr(osr),
        .status(isIn ? 0 : statusVal), .crc(crcValue), .value(srcVal)
    );

    assign srcData = srcVal;

    // XOR: destination ^= source, for the destinations that can be read back (X, Y, ISR, OSR)
    logic [31:0] dstVal;
    always_comb begin
        case (movDest_t'(cur[7:5]))
            MOV_X:   dstVal = x;
            MOV_Y:   dstVal = y;
            MOV_ISR: dstVal = isr;
            MOV_OSR: dstVal = osr;
            default: dstVal = 0;
        endcase
    end
    assign movData = (movOp_t'(cur[4:3]) == MOV_OP_INVERT)  ? ~srcVal :
                     (movOp_t'(cur[4:3]) == MOV_OP_REVERSE) ? bitReverse(srcVal) :
                     (movOp_t'(cur[4:3]) == MOV_OP_XOR)     ? (dstVal ^ srcVal) : srcVal;

    // ---------------------------------------------------------------- IN
    PioShiftIn shiftIn (
        .srcVal(srcVal), .isr(isr), .isrCount(isrCount), .bitCnt(bitCnt),
        .shiftRight(shiftCfg.inShiftRight), .nIsr(inIsr), .nIsrCount(inCount)
    );

    // ---------------------------------------------------------------- OUT
    // autopull first if the OSR is exhausted, then shift
    assign pullNow = shiftCfg.autoPull && (osrCount >= pullThr);
    PioShiftOut shiftOut (
        .osr(pullNow ? txRdData : osr), .osrCount(pullNow ? 6'(0) : osrCount),
        .bitCnt(bitCnt), .shiftRight(shiftCfg.outShiftRight),
        .data(outData), .nOsr(outOsr), .nOsrCount(outCount)
    );
endmodule
