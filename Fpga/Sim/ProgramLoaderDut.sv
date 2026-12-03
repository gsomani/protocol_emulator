// FrameParser + ProgramLoader + PioConfigRegs + PioProgramRam with plain ports, the top
// level of the C++ testbench (ProgramLoaderTb.cpp). The interfaces are made here and the
// members the testbench reads are brought out.
`default_nettype none

module ProgramLoaderDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic        byteValid,
    input  logic [7:0]  byteData,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  rdAddr,
    output logic [15:0] rdData,
    output logic        loadOk,
    output logic        run,
    output logic        endBad,
    output logic [2:0]  status,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapBottom,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapTop,
    output logic [2:0]  sideSetCount,
    output logic        sideSetOpt,
    output logic        sideSetPindirs,
    output logic        relativeJumps,
    output logic [15:0] clkDivInt,
    output logic [7:0]  clkDivFrac,
    output logic [4:0]  inBase,
    output logic [4:0]  outBase,
    output logic [5:0]  outCount,
    output logic [4:0]  setBase,
    output logic [2:0]  setCount,
    output logic [4:0]  sideBase,
    output logic [4:0]  jmpPin,
    output logic [31:0] pinsOutInit,
    output logic [31:0] pinsDirInit,
    output logic [7:0]  padOeInvert,
    output logic        inShiftRight,
    output logic        outShiftRight,
    output logic        autoPush,
    output logic        autoPull,
    output logic [4:0]  pushThresh,
    output logic [4:0]  pullThresh,
    output logic [1:0]  statusSel,
    output logic [3:0]  statusN,
    output logic        crcReflected,
    output logic        crcFeedIn,
    output logic        crcFeedOut,
    output logic [31:0] crcPoly,
    output logic [31:0] crcInit,
    output logic [31:0] crcXorOut,
    output logic [31:0] crcResidue
);
    ByteStreamIf rxBytes ();
    assign rxBytes.data  = byteData;
    assign rxBytes.valid = byteValid;
    FrameIf parsed ();
    FrameParser #(.TIMEOUT_CLKS(200)) parser (.clk(clk), .rstN(rstN), .bytes(rxBytes), .frame(parsed));
    assign endBad = parsed.endBad;
    assign status = parsed.status;

    WritePortIf #(.ADDR_W(6), .DATA_W(8))  cfgWr ();
    WritePortIf #(.ADDR_W(PioIsaPkg::PROG_ADDR_BITS), .DATA_W(16)) progWr ();
    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frame(parsed), .cfg(cfgWr), .ram(progWr), .run(run), .loadOk(loadOk));

    PioProgramCfgIf progCfg ();
    PioClockCfgIf   clkCfg ();
    PioPinCfgIf     pinCfg ();
    PioShiftCfgIf   shiftCfg ();
    PioConfigRegs regs (.clk(clk), .rstN(rstN), .cfgWr(cfgWr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));

    PioProgramRam ram (.clk(clk), .wr(progWr), .rdAddr(rdAddr), .rdData(rdData));

    assign wrapBottom     = progCfg.wrapBottom;
    assign wrapTop        = progCfg.wrapTop;
    assign sideSetCount   = progCfg.sideSetCount;
    assign sideSetOpt     = progCfg.sideSetOpt;
    assign sideSetPindirs = progCfg.sideSetPindirs;
    assign relativeJumps  = progCfg.relativeJumps;
    assign clkDivInt      = clkCfg.clkDivInt;
    assign clkDivFrac     = clkCfg.clkDivFrac;
    assign inBase         = pinCfg.inBase;
    assign outBase        = pinCfg.outBase;
    assign outCount       = pinCfg.outCount;
    assign setBase        = pinCfg.setBase;
    assign setCount       = pinCfg.setCount;
    assign sideBase       = pinCfg.sideBase;
    assign jmpPin         = pinCfg.jmpPin;
    assign pinsOutInit    = pinCfg.pinsOutInit;
    assign pinsDirInit    = pinCfg.pinsDirInit;
    assign padOeInvert    = pinCfg.padOeInvert;
    assign inShiftRight   = shiftCfg.inShiftRight;
    assign outShiftRight  = shiftCfg.outShiftRight;
    assign autoPush       = shiftCfg.autoPush;
    assign autoPull       = shiftCfg.autoPull;
    assign pushThresh     = shiftCfg.pushThresh;
    assign pullThresh     = shiftCfg.pullThresh;
    assign statusSel      = shiftCfg.statusSel;
    assign crcReflected   = shiftCfg.crcReflected;
    assign crcFeedIn      = shiftCfg.crcFeedIn;
    assign crcFeedOut     = shiftCfg.crcFeedOut;
    assign crcPoly        = shiftCfg.crcPoly;
    assign crcInit        = shiftCfg.crcInit;
    assign crcXorOut      = shiftCfg.crcXorOut;
    assign crcResidue     = shiftCfg.crcResidue;
    assign statusN        = shiftCfg.statusN;
endmodule
