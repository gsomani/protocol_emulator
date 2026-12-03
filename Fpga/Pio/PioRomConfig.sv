// Fills the four configuration interfaces (PioProgramCfgIf, PioClockCfgIf,
// PioPinCfgIf, PioShiftCfgIf) for a PioEngine whose program comes from a generated
// ROM (Tools/PioToHex): the wrap and side-set settings come from the ROM's outputs,
// the rest are parameters (defaults: UART-style, shift right, no autopush/pull).
// Used by UartEcho and the hand-wired engine testbenches; the UART-over-link design
// fills the same interfaces from PioConfigRegs instead.
`default_nettype none

module PioRomConfig #(
    parameter logic [15:0] CLK_DIV_INT     = 1,
    parameter logic [7:0]  CLK_DIV_FRAC    = 0,
    parameter logic [4:0]  IN_BASE         = 0,
    parameter logic [4:0]  OUT_BASE        = 0,
    parameter logic [5:0]  OUT_COUNT       = 0,
    parameter logic [4:0]  SET_BASE        = 0,
    parameter logic [2:0]  SET_COUNT       = 0,
    parameter logic [4:0]  SIDE_BASE       = 0,
    parameter logic [4:0]  JMP_PIN         = 0,
    parameter logic        IN_SHIFT_RIGHT  = 1'b1,
    parameter logic        OUT_SHIFT_RIGHT = 1'b1,
    parameter logic        AUTO_PUSH       = 1'b0,
    parameter logic        AUTO_PULL       = 1'b0,
    parameter logic [4:0]  PUSH_THRESH     = 0,
    parameter logic [4:0]  PULL_THRESH     = 0,
    parameter logic [1:0]  STATUS_SEL      = 2'd0,
    parameter logic [3:0]  STATUS_N        = 0,
    parameter logic [31:0] PINS_OUT_INIT   = 0,
    parameter logic [31:0] PINS_DIR_INIT   = 0,
    // the CRC unit (off unless a program feeds it: crcFeedIn / crcFeedOut, then `set crc`)
    // (the four numbers are in the engine's CRC domain: left-aligned, a reflected CRC's bit-reversed; see PioCrc and Tools/PioCrcModel.py engineWords)
    parameter logic        CRC_REFLECTED   = 1'b0,
    parameter logic        CRC_FEED_IN     = 1'b0,
    parameter logic        CRC_FEED_OUT    = 1'b0,
    parameter logic [31:0] CRC_POLY        = 0,
    parameter logic [31:0] CRC_INIT        = 0,
    parameter logic [31:0] CRC_XOR_OUT     = 0,
    parameter logic [31:0] CRC_RESIDUE     = 0,
    parameter logic        RELATIVE_JUMPS  = 1'b0       // the ROM holds a program assembled with relative jumps (PioToHex --relative)
) (
    // from the ROM module
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wrapBottom,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wrapTop,
    input  logic [2:0]  sideSetCount,
    input  logic        sideSetOpt,
    input  logic        sideSetPindirs,

    PioProgramCfgIf.regs progCfg,

    PioClockCfgIf.regs   clkCfg,

    PioPinCfgIf.regs     pinCfg,

    PioShiftCfgIf.regs   shiftCfg
);
    assign progCfg.wrapBottom     = wrapBottom;
    assign progCfg.wrapTop        = wrapTop;
    assign progCfg.sideSetCount   = sideSetCount;
    assign progCfg.sideSetOpt     = sideSetOpt;
    assign progCfg.sideSetPindirs = sideSetPindirs;
    assign progCfg.relativeJumps  = RELATIVE_JUMPS;
    assign clkCfg.clkDivInt      = CLK_DIV_INT;
    assign clkCfg.clkDivFrac     = CLK_DIV_FRAC;
    assign pinCfg.inBase         = IN_BASE;
    assign pinCfg.outBase        = OUT_BASE;
    assign pinCfg.outCount       = OUT_COUNT;
    assign pinCfg.setBase        = SET_BASE;
    assign pinCfg.setCount       = SET_COUNT;
    assign pinCfg.sideBase       = SIDE_BASE;
    assign pinCfg.jmpPin         = JMP_PIN;
    assign shiftCfg.inShiftRight   = IN_SHIFT_RIGHT;
    assign shiftCfg.outShiftRight  = OUT_SHIFT_RIGHT;
    assign shiftCfg.autoPush       = AUTO_PUSH;
    assign shiftCfg.autoPull       = AUTO_PULL;
    assign shiftCfg.pushThresh     = PUSH_THRESH;
    assign shiftCfg.pullThresh     = PULL_THRESH;
    assign shiftCfg.statusSel      = STATUS_SEL;
    assign shiftCfg.statusN        = STATUS_N;
    assign shiftCfg.crcReflected   = CRC_REFLECTED;
    assign shiftCfg.crcFeedIn      = CRC_FEED_IN;
    assign shiftCfg.crcFeedOut     = CRC_FEED_OUT;
    assign shiftCfg.crcPoly        = CRC_POLY;
    assign shiftCfg.crcInit        = CRC_INIT;
    assign shiftCfg.crcXorOut      = CRC_XOR_OUT;
    assign shiftCfg.crcResidue     = CRC_RESIDUE;
    assign pinCfg.pinsOutInit    = PINS_OUT_INIT;
    assign pinCfg.pinsDirInit    = PINS_DIR_INIT;
    assign pinCfg.padOeInvert    = 0;
endmodule
