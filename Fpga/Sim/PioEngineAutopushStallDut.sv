// The design under test of the autopush stall test (PioEngineTb.cpp, function runStall), with
// plain ports: the program `in pins, 8 ; jmp 0` with autopush at 16 bits, pins held at 0xA5 and
// a 4-word RX FIFO. The testbench enables the engine and reads the RX FIFO.
`timescale 1ns/1ps
`default_nettype none

module PioEngineAutopushStallDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic        en,
    input  logic        rdEn,
    output logic        rxEmpty,
    output logic [3:0]  rxLevel,
    output logic [31:0] rxData
);
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  addr;
    logic [15:0] instr;
    assign instr = (addr == 0) ? 16'h4008 : 16'h0000;      // in pins, 8 ; jmp 0

    PioProgramCfgIf progCfg ();
    PioClockCfgIf   clkCfg ();
    PioPinCfgIf     pinCfg ();
    PioShiftCfgIf   shiftCfg ();
    assign progCfg.wrapBottom = 0;  assign progCfg.wrapTop = 1;
    assign progCfg.sideSetCount = 0;  assign progCfg.sideSetOpt = 0;  assign progCfg.sideSetPindirs = 0;
    assign clkCfg.clkDivInt = 1;  assign clkCfg.clkDivFrac = 0;
    assign pinCfg.inBase = 0;  assign pinCfg.outBase = 0;  assign pinCfg.outCount = 0;
    assign pinCfg.setBase = 0;  assign pinCfg.setCount = 0;
    assign pinCfg.sideBase = 0;  assign pinCfg.jmpPin = 0;
    assign pinCfg.pinsOutInit = 0;  assign pinCfg.pinsDirInit = 0;  assign pinCfg.padOeInvert = 0;
    assign shiftCfg.inShiftRight = 0;  assign shiftCfg.outShiftRight = 1;
    assign shiftCfg.autoPush = 1;  assign shiftCfg.autoPull = 0;
    assign shiftCfg.pushThresh = 16;  assign shiftCfg.pullThresh = 0;
    assign shiftCfg.statusSel = 0;  assign shiftCfg.statusN = 0;
    assign shiftCfg.crcReflected = 0;  assign shiftCfg.crcFeedIn = 0;  assign shiftCfg.crcFeedOut = 0;
    assign shiftCfg.crcPoly = 0;  assign shiftCfg.crcInit = 0;  assign shiftCfg.crcXorOut = 0;  assign shiftCfg.crcResidue = 0;

    PioPinsIf pins ();
    TxPortIf  tx ();
    RxPortIf  rx ();
    assign pins.pinsIn = 32'h0000_00A5;
    assign tx.wrEn     = 0;
    assign tx.wrData   = 0;
    assign rx.rdEn     = rdEn;
    assign rxEmpty     = rx.empty;
    assign rxLevel     = rx.level;
    assign rxData      = rx.rdData;

    logic [7:0] irq;
    PioEngine #(.SM_ID(0), .FIFO_DEPTH(4)) eng (
        .clk(clk), .rstN(rstN), .enable(en), .instrAddr(addr), .instr(instr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg),
        .pins(pins), .tx(tx), .rx(rx), .irqFlags(irq), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());
endmodule
