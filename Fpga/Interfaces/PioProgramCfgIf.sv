// Settings that belong to the program: wrap bounds and side-set layout, as the
// assembler reports them (PioToHex writes them into a generated ROM; a load frame
// carries them). Driven by PioConfigRegs or PioRomConfig; read by the engine.
`default_nettype none

interface PioProgramCfgIf;
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wrapBottom;
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wrapTop;
    logic [2:0]  sideSetCount;      // includes the enable bit when optional
    logic        sideSetOpt;
    logic        sideSetPindirs;
    logic        relativeJumps;     // JMP's address field is a signed offset from the jump's own address (-16 .. +15), not an absolute address

    modport regs (output wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs, relativeJumps);
    modport user (input  wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs, relativeJumps);
endinterface
