// Decodes the fields of a PIO instruction that depend on the side-set and
// shift-threshold configuration: delay, side-set value, bit count, thresholds.
// Thresholds and bit counts of 0 mean 32.
`default_nettype none

module PioDecode (
    /* verilator lint_off UNUSEDSIGNAL */  // bits 13-15 (opcode) and 5-7 (operand fields) are decoded elsewhere
    input  logic [15:0] cur,
    /* verilator lint_on UNUSEDSIGNAL */
    PioProgramCfgIf.user progCfg,       // sideSetCount includes the enable bit when optional
    PioShiftCfgIf.user   shiftCfg,      // push and pull thresholds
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
    assign delayBits = 5 - progCfg.sideSetCount;

    assign delayVal  = delayFld & ((1 << delayBits) - 1);
    assign sideRaw   = delayFld >> delayBits;
    assign sideEn    = progCfg.sideSetOpt ? sideRaw[progCfg.sideSetCount - 1] : 1'b1;
    assign sideBitsN = progCfg.sideSetCount - {2'b00, progCfg.sideSetOpt};
    assign bitCnt    = (cur[4:0] == 0) ? 32 : {1'b0, cur[4:0]};
    assign pushThr   = (shiftCfg.pushThresh == 0) ? 32 : {1'b0, shiftCfg.pushThresh};
    assign pullThr   = (shiftCfg.pullThresh == 0) ? 32 : {1'b0, shiftCfg.pullThresh};
endmodule
