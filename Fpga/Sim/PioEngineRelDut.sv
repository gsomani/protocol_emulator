// The design under test of the relative-jump test (PioEngineTb.cpp, function runRel), with plain ports: TestRel (57 words, assembled with
// relative jumps) on an engine with relativeJumps set. The testbench enables the engine, writes the TX FIFO and drains the RX FIFO.
`timescale 1ns/1ps
`default_nettype none

module PioEngineRelDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic        en,
    input  logic        wrEn,
    input  logic [31:0] wrData,
    input  logic        rdEn,
    output logic        rxEmpty,
    output logic [31:0] rxData
);
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] addr; logic [15:0] instr;
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wb, wt; logic [2:0] sc; logic so, sp;
    TestRelRom rom(.addr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                   .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp));
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioRomConfig #(.OUT_COUNT(1), .SET_COUNT(1), .RELATIVE_JUMPS(1'b1)) romCfg (
        .wrapBottom(wb), .wrapTop(wt), .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
    PioPinsIf pins ();
    TxPortIf  tx ();
    RxPortIf  rx ();
    logic [7:0] irq;
    assign pins.pinsIn = 0;
    assign tx.wrEn     = wrEn;
    assign tx.wrData   = wrData;
    assign rx.rdEn     = rdEn;
    assign rxEmpty     = rx.empty;
    assign rxData      = rx.rdData;
    PioEngine #(.SM_ID(0)) eng (
        .clk(clk), .rstN(rstN), .enable(en), .instrAddr(addr), .instr(instr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx), .irqFlags(irq), .irqClear(0));
endmodule
