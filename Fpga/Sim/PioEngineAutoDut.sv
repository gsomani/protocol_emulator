// The design under test of the autopush / autopull test (PioEngineTb.cpp, function runAuto),
// with plain ports: TestAuto at autopush threshold 16 and autopull threshold 16. The testbench
// enables the engine, writes the TX FIFO and drains the RX FIFO.
`timescale 1ns/1ps
`default_nettype none

module PioEngineAutoDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic        en,
    input  logic        wrEn,
    input  logic [31:0] wrData,
    input  logic        rdEn,
    output logic        rxEmpty,
    output logic [31:0] rxData
);
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] auAddr; logic [15:0] auInstr;
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] auWb, auWt; logic [2:0] auSc; logic auSo, auSp;
    TestAutoRom auRom(.addr(auAddr), .instr(auInstr), .wrapBottom(auWb), .wrapTop(auWt),
                      .sideSetCount(auSc), .sideSetOpt(auSo), .sideSetPindirs(auSp));
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioRomConfig #(.OUT_COUNT(1), .SET_COUNT(1), .AUTO_PUSH(1'b1), .AUTO_PULL(1'b1),
                   .PUSH_THRESH(16), .PULL_THRESH(16)) romCfg (
        .wrapBottom(auWb), .wrapTop(auWt), .sideSetCount(auSc), .sideSetOpt(auSo), .sideSetPindirs(auSp),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
    PioPinsIf pins ();
    TxPortIf  tx ();
    RxPortIf  rx ();
    logic [7:0] auIrq;
    assign pins.pinsIn = 0;
    assign tx.wrEn     = wrEn;
    assign tx.wrData   = wrData;
    assign rx.rdEn     = rdEn;
    assign rxEmpty     = rx.empty;
    assign rxData      = rx.rdData;
    PioEngine #(.SM_ID(0)) au (
        .clk(clk), .rstN(rstN), .enable(en), .instrAddr(auAddr), .instr(auInstr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx), .irqFlags(auIrq), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());
endmodule
