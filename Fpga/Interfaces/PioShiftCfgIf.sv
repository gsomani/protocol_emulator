// Shift control of the ISR and OSR (direction, autopush/autopull and thresholds)
// and the source of MOV ... STATUS.
`default_nettype none

interface PioShiftCfgIf;
    logic        inShiftRight;
    logic        outShiftRight;
    logic        autoPush;
    logic        autoPull;
    logic [4:0]  pushThresh;        // 0 means 32
    logic [4:0]  pullThresh;

    logic        statusSel;         // 0 = TX level < statusN, 1 = RX level < statusN
    logic [3:0]  statusN;

    modport regs (output inShiftRight, outShiftRight, autoPush, autoPull, pushThresh, pullThresh, statusSel, statusN);
    modport user (input  inShiftRight, outShiftRight, autoPush, autoPull, pushThresh, pullThresh, statusSel, statusN);
endinterface
