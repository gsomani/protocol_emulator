// Every setting of one PIO state machine: the program-dependent ones the assembler
// reports (wrap, side-set), the clock divider, pin mapping, shift control, STATUS
// source, initial pin values and the pad output-enable inversion. PioConfigRegs
// drives it from a load frame; the engine reads it.
`default_nettype none

interface PioConfigIf;
    logic [4:0]  wrapBottom;
    logic [4:0]  wrapTop;
    logic [2:0]  sideSetCount;      // includes the enable bit when optional
    logic        sideSetOpt;
    logic        sideSetPindirs;

    logic [15:0] clkDivInt;         // divide = clkDivInt + clkDivFrac / 256
    logic [7:0]  clkDivFrac;

    logic [4:0]  inBase;
    logic [4:0]  outBase;
    logic [5:0]  outCount;
    logic [4:0]  setBase;
    logic [2:0]  setCount;
    logic [4:0]  sideBase;
    logic [4:0]  jmpPin;

    logic        inShiftRight;
    logic        outShiftRight;
    logic        autoPush;
    logic        autoPull;
    logic [4:0]  pushThresh;        // 0 means 32
    logic [4:0]  pullThresh;

    logic        statusSel;         // MOV ... STATUS: 0 = TX level < statusN, 1 = RX level < statusN
    logic [3:0]  statusN;

    logic [31:0] pinsOutInit;
    logic [31:0] pinsDirInit;
    logic [7:0]  padOeInvert;       // pad n drives when its direction bit is 0 (open drain)

    modport regs (output wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs,
                         clkDivInt, clkDivFrac, inBase, outBase, outCount, setBase, setCount,
                         sideBase, jmpPin, inShiftRight, outShiftRight, autoPush, autoPull,
                         pushThresh, pullThresh, statusSel, statusN, pinsOutInit, pinsDirInit,
                         padOeInvert);
    modport user (input  wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs,
                         clkDivInt, clkDivFrac, inBase, outBase, outCount, setBase, setCount,
                         sideBase, jmpPin, inShiftRight, outShiftRight, autoPush, autoPull,
                         pushThresh, pullThresh, statusSel, statusN, pinsOutInit, pinsDirInit,
                         padOeInvert);
endinterface
