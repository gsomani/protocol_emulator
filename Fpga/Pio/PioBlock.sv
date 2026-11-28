// Generic PIO block: a PioEngine with a writable program memory. No protocol is
// built in; load any program through the `prog` port while `enable` is low,
// set the program-dependent settings (wrap, side-set) and the pin/shift/clock
// configuration (all in the PioConfigIf), then raise `enable`. The settings the
// assembler reports for a program (wrap target/source, side-set bits/optional/
// pindirs) come from that interface instead of a generated ROM.
//
// One state machine for now; more can be added behind the same interfaces later.
`default_nettype none

module PioBlock #(
    parameter SM_ID      = 0,
    parameter FIFO_DEPTH = 4
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        enable,           // low: held in reset state, program may be (re)loaded

    WritePortIf.target  prog,             // program memory write port
    PioConfigIf.user    cfg,              // settings, clock divider, pin mapping, shift control
    PioPinsIf.engine    pins,             // pads
    TxPortIf.fifo       tx,               // CPU side of the TX FIFO
    RxPortIf.fifo       rx,               // CPU side of the RX FIFO

    // IRQ flags
    output logic [7:0]  irqFlags,
    input  logic [7:0]  irqClear
);
    logic [4:0]  instrAddr;
    logic [15:0] instr;

    PioProgramRam programRam (.clk(clk), .wr(prog), .rdAddr(instrAddr), .rdData(instr));

    PioEngine #(.SM_ID(SM_ID), .FIFO_DEPTH(FIFO_DEPTH)) engine (
        .clk(clk), .rstN(rstN), .enable(enable),
        .clkDivInt(cfg.clkDivInt), .clkDivFrac(cfg.clkDivFrac),
        .instrAddr(instrAddr), .instr(instr),
        .wrapBottom(cfg.wrapBottom), .wrapTop(cfg.wrapTop),
        .sideSetCount(cfg.sideSetCount), .sideSetOpt(cfg.sideSetOpt), .sideSetPindirs(cfg.sideSetPindirs),
        .inBase(cfg.inBase), .outBase(cfg.outBase), .outCount(cfg.outCount),
        .setBase(cfg.setBase), .setCount(cfg.setCount), .sideBase(cfg.sideBase), .jmpPin(cfg.jmpPin),
        .inShiftRight(cfg.inShiftRight), .outShiftRight(cfg.outShiftRight),
        .autoPush(cfg.autoPush), .autoPull(cfg.autoPull),
        .pushThresh(cfg.pushThresh), .pullThresh(cfg.pullThresh),
        .statusSel(cfg.statusSel), .statusN(cfg.statusN),
        .pinsIn(pins.pinsIn), .pinsOutInit(cfg.pinsOutInit), .pinsDirInit(cfg.pinsDirInit),
        .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir),
        .txWrEn(tx.wrEn), .txWrData(tx.wrData), .txFull(tx.full), .txLevel(tx.level),
        .rxRdEn(rx.rdEn), .rxRdData(rx.rdData), .rxEmpty(rx.empty), .rxLevel(rx.level),
        .irqFlags(irqFlags), .irqClear(irqClear)
    );
endmodule
