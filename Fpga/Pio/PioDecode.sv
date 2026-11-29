// Decodes the fields of a PIO instruction that depend on the side-set and
// shift-threshold configuration: delay, side-set value, bit count, thresholds.
// Thresholds and bit counts of 0 mean 32.
`default_nettype none

module PioDecode (
    /* verilator lint_off UNUSEDSIGNAL */  // bits 13-15 (opcode) and 5-7 (operand fields) are decoded elsewhere
    input  logic [15:0] cur,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [2:0]  sideSetCount,   // includes the enable bit when optional
    input  logic        sideSetOpt,
    input  logic [4:0]  pushThresh,
    input  logic [4:0]  pullThresh,
    output logic [4:0]  delayVal,
    output logic [4:0]  sideRaw,        // side-set field (enable bit included when optional)
    output logic        sideEn,         // side-set applies to this instruction
    output logic [2:0]  sideBitsN,      // number of side-set pins
    output logic [5:0]  bitCnt,         // IN/OUT bit count
    output logic [5:0]  pushThr,
    output logic [5:0]  pullThr
);
    logic [4:0] delayFld;
    assign delayFld = cur[12:8];
    logic [2:0] delayBits;
    assign delayBits = 3'd5 - sideSetCount;

    assign delayVal  = delayFld & ((5'd1 << delayBits) - 5'd1);
    assign sideRaw   = delayFld >> delayBits;
    assign sideEn    = sideSetOpt ? sideRaw[sideSetCount - 3'd1] : 1'b1;
    assign sideBitsN = sideSetCount - {2'b00, sideSetOpt};
    assign bitCnt    = (cur[4:0] == 5'd0) ? 6'd32 : {1'b0, cur[4:0]};
    assign pushThr   = (pushThresh == 5'd0) ? 6'd32 : {1'b0, pushThresh};
    assign pullThr   = (pullThresh == 5'd0) ? 6'd32 : {1'b0, pullThresh};
endmodule
