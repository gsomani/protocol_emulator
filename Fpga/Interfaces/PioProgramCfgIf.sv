// Settings that belong to the program: wrap bounds and side-set layout, as the
// assembler reports them (PioToHex writes them into a generated ROM; a load frame
// carries them). Driven by PioConfigRegs or PioRomConfig; read by the engine.
`default_nettype none

interface PioProgramCfgIf;
    logic [4:0]  wrapBottom;
    logic [4:0]  wrapTop;
    logic [2:0]  sideSetCount;      // includes the enable bit when optional
    logic        sideSetOpt;
    logic        sideSetPindirs;

    modport regs (output wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs);
    modport user (input  wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs);
endinterface
