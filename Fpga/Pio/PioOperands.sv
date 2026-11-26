// Operand preparation for PioExecute: instruction field decode, the IN/MOV
// source mux, the MOV transform and the IN/OUT shift results (with the
// autopull decision for OUT). Purely combinational.
`default_nettype none

module PioOperands (
    input  logic [15:0] cur,
    // configuration
    input  logic [2:0]  sideSetCount,
    input  logic        sideSetOpt,
    input  logic [4:0]  inBase,
    input  logic        inShiftRight, outShiftRight, autoPull,
    input  logic [4:0]  pushThresh, pullThresh,
    input  logic        statusSel,
    input  logic [3:0]  statusN,
    // state
    input  logic [31:0] x, y, osr, isr,
    input  logic [5:0]  osrCount, isrCount,
    input  logic [31:0] pinsSync, txRdData,
    input  logic [3:0]  txLevel, rxLevel,
    // decoded fields
    output logic [4:0]  delayVal, sideRaw,
    output logic        sideEn,
    output logic [2:0]  sideBitsN,
    output logic [5:0]  bitCnt, pushThr, pullThr,
    // MOV result and IN/OUT shift results
    output logic [31:0] movData,
    output logic [31:0] inIsr,
    output logic [5:0]  inCount,
    output logic        pullNow,      // OUT needs an autopull first
    output logic [31:0] outData, outOsr,
    output logic [5:0]  outCount
);
    function automatic logic [31:0] rotr32(input logic [31:0] v, input logic [4:0] n);
        rotr32 = (v >> n) | (v << (6'd32 - {1'b0, n}));
    endfunction

    function automatic logic [31:0] bitReverse(input logic [31:0] v);
        integer k;
        begin
            for (k = 0; k < 32; k = k + 1) bitReverse[k] = v[31 - k];
        end
    endfunction

    PioDecode decode (
        .cur(cur), .sideSetCount(sideSetCount), .sideSetOpt(sideSetOpt),
        .pushThresh(pushThresh), .pullThresh(pullThresh),
        .delayVal(delayVal), .sideRaw(sideRaw), .sideEn(sideEn), .sideBitsN(sideBitsN),
        .bitCnt(bitCnt), .pushThr(pushThr), .pullThr(pullThr)
    );

    // ---------------------------------------------------------------- IN / MOV source
    logic isIn;
    assign isIn = (cur[15:13] == 3'b010);
    logic [31:0] pinsRot;
    assign pinsRot = rotr32(pinsSync, inBase);
    logic statusLow;
    assign statusLow = statusSel ? ({28'd0, rxLevel} < {28'd0, statusN})
                                      : ({28'd0, txLevel} < {28'd0, statusN});
    logic [31:0] statusVal;
    assign statusVal = statusLow ? 32'hFFFF_FFFF : 32'd0;

    logic [31:0] srcVal;
    PioSourceMux srcMux (
        .sel(isIn ? cur[7:5] : cur[2:0]), .pins(pinsRot), .x(x), .y(y), .isr(isr), .osr(osr),
        .status(isIn ? 32'd0 : statusVal), .value(srcVal)
    );

    assign movData = (cur[4:3] == 2'b01) ? ~srcVal :
                     (cur[4:3] == 2'b10) ? bitReverse(srcVal) : srcVal;

    // ---------------------------------------------------------------- IN
    PioShiftIn shiftIn (
        .srcVal(srcVal), .isr(isr), .isrCount(isrCount), .bitCnt(bitCnt),
        .shiftRight(inShiftRight), .nIsr(inIsr), .nIsrCount(inCount)
    );

    // ---------------------------------------------------------------- OUT
    // autopull first if the OSR is exhausted, then shift
    assign pullNow = autoPull && (osrCount >= pullThr);
    PioShiftOut shiftOut (
        .osr(pullNow ? txRdData : osr), .osrCount(pullNow ? 6'd0 : osrCount),
        .bitCnt(bitCnt), .shiftRight(outShiftRight),
        .data(outData), .nOsr(outOsr), .nOsrCount(outCount)
    );
endmodule
