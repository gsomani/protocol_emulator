// The design under test of the UartRx framing error test (PioEngineTb.cpp, function runFrameErr),
// with plain ports: UartRx as state machine 1 at divider 2. The testbench drives the input line
// (errLine) and reads the RX FIFO level and the IRQ flags.
`timescale 1ns/1ps
`default_nettype none

module PioEngineFrameErrDut (
    input  logic       clk,
    input  logic       rstN,
    input  logic       en,
    input  logic       errLine,
    output logic [3:0] rxLevel,
    output logic [7:0] irq
);
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] feAddr; logic [15:0] feInstr;
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] feWb, feWt; logic [2:0] feSc; logic feSo, feSp;
    UartRxRom feRom(.addr(feAddr), .instr(feInstr), .wrapBottom(feWb), .wrapTop(feWt),
                    .sideSetCount(feSc), .sideSetOpt(feSo), .sideSetPindirs(feSp));
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioRomConfig #(.CLK_DIV_INT(2), .OUT_COUNT(1), .SET_COUNT(1)) romCfg (
        .wrapBottom(feWb), .wrapTop(feWt), .sideSetCount(feSc), .sideSetOpt(feSo), .sideSetPindirs(feSp),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
    PioPinsIf pins ();
    TxPortIf  tx ();
    RxPortIf  rx ();
    logic [7:0] feIrq;
    assign pins.pinsIn = {31'(0), errLine};
    assign tx.wrEn     = 0;
    assign tx.wrData   = 0;
    assign rx.rdEn     = 0;
    assign rxLevel     = rx.level;
    assign irq         = feIrq;
    PioEngine #(.SM_ID(1)) fe (
        .clk(clk), .rstN(rstN), .enable(en), .instrAddr(feAddr), .instr(feInstr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx), .irqFlags(feIrq), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());
endmodule
