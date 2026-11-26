// Generic PIO block: a PioEngine with a writable program memory. No protocol is
// built in; load any program through the progWr* port while `enable` is low,
// set the program-dependent settings (wrap, side-set) and the pin/shift/clock
// configuration, then raise `enable`. The settings the assembler reports for a
// program (wrap target/source, side-set bits/optional/pindirs) are inputs here
// instead of coming from a generated ROM.
//
// One state machine for now; the ports match PioEngine so more can be added
// behind the same interface later.
`default_nettype none

module PioBlock #(
    parameter SM_ID      = 0,
    parameter FIFO_DEPTH = 4
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        enable,           // low: held in reset state, program may be (re)loaded

    // program memory write port
    input  logic        progWrEn,
    input  logic [4:0]  progWrAddr,
    input  logic [15:0] progWrData,

    // program-dependent settings
    input  logic [4:0]  wrapBottom,
    input  logic [4:0]  wrapTop,
    input  logic [2:0]  sideSetCount,     // includes the enable bit when optional
    input  logic        sideSetOpt,
    input  logic        sideSetPindirs,

    // clock divider: divide = clkDivInt + clkDivFrac / 256
    input  logic [15:0] clkDivInt,
    input  logic [7:0]  clkDivFrac,

    // pin mapping
    input  logic [4:0]  inBase,
    input  logic [4:0]  outBase,
    input  logic [5:0]  outCount,
    input  logic [4:0]  setBase,
    input  logic [2:0]  setCount,
    input  logic [4:0]  sideBase,
    input  logic [4:0]  jmpPin,

    // shift control (thresholds: 0 means 32)
    input  logic        inShiftRight,
    input  logic        outShiftRight,
    input  logic        autoPush,
    input  logic        autoPull,
    input  logic [4:0]  pushThresh,
    input  logic [4:0]  pullThresh,

    // MOV ... STATUS: statusSel 0 = TX level < statusN, 1 = RX level < statusN
    input  logic        statusSel,
    input  logic [3:0]  statusN,

    // pads
    input  logic [31:0] pinsIn,
    input  logic [31:0] pinsOutInit,
    input  logic [31:0] pinsDirInit,
    output logic [31:0] pinsOut,
    output logic [31:0] pinsDir,

    // CPU side of the FIFOs
    input  logic        txWrEn,
    input  logic [31:0] txWrData,
    output logic        txFull,
    output logic [3:0]  txLevel,
    input  logic        rxRdEn,
    output logic [31:0] rxRdData,
    output logic        rxEmpty,
    output logic [3:0]  rxLevel,

    // IRQ flags
    output logic [7:0]  irqFlags,
    input  logic [7:0]  irqClear
);
    logic [4:0]  instrAddr;
    logic [15:0] instr;

    PioProgramRam programRam (
        .clk(clk), .wrEn(progWrEn), .wrAddr(progWrAddr), .wrData(progWrData),
        .rdAddr(instrAddr), .rdData(instr)
    );

    PioEngine #(.SM_ID(SM_ID), .FIFO_DEPTH(FIFO_DEPTH)) engine (
        .clk(clk), .rstN(rstN), .enable(enable),
        .clkDivInt(clkDivInt), .clkDivFrac(clkDivFrac),
        .instrAddr(instrAddr), .instr(instr),
        .wrapBottom(wrapBottom), .wrapTop(wrapTop),
        .sideSetCount(sideSetCount), .sideSetOpt(sideSetOpt), .sideSetPindirs(sideSetPindirs),
        .inBase(inBase), .outBase(outBase), .outCount(outCount),
        .setBase(setBase), .setCount(setCount), .sideBase(sideBase), .jmpPin(jmpPin),
        .inShiftRight(inShiftRight), .outShiftRight(outShiftRight),
        .autoPush(autoPush), .autoPull(autoPull),
        .pushThresh(pushThresh), .pullThresh(pullThresh),
        .statusSel(statusSel), .statusN(statusN),
        .pinsIn(pinsIn), .pinsOutInit(pinsOutInit), .pinsDirInit(pinsDirInit),
        .pinsOut(pinsOut), .pinsDir(pinsDir),
        .txWrEn(txWrEn), .txWrData(txWrData), .txFull(txFull), .txLevel(txLevel),
        .rxRdEn(rxRdEn), .rxRdData(rxRdData), .rxEmpty(rxEmpty), .rxLevel(rxLevel),
        .irqFlags(irqFlags), .irqClear(irqClear)
    );
endmodule
