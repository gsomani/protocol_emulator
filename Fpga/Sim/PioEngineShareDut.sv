// The design under test of the shared-IRQ-flag test (PioEngineTb.cpp, function runShare), with plain ports: two engines, TestShareA and TestShareB, that share
// the eight IRQ flags as PioLoadCore's two engines do (each keeps a copy and passes its set and clear requests to the other). The testbench enables the engines,
// drains both RX FIFOs and compares the two copies of the flags every clock.
`timescale 1ns/1ps
`default_nettype none

module PioEngineShareDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic [1:0]  en,
    input  logic [1:0]  rxRd,
    output logic [1:0]  rxEmpty,
    output logic [31:0] rxData0,
    output logic [31:0] rxData1,
    output logic [7:0]  irq0,
    output logic [7:0]  irq1
);
    logic [4:0]  addr0, addr1;  logic [15:0] instr0, instr1;
    logic [4:0]  wb0, wt0, wb1, wt1;  logic [2:0] sc0, sc1;  logic so0, so1, sp0, sp1;
    TestShareARom romA(.addr(addr0), .instr(instr0), .wrapBottom(wb0), .wrapTop(wt0), .sideSetCount(sc0), .sideSetOpt(so0), .sideSetPindirs(sp0));
    TestShareBRom romB(.addr(addr1), .instr(instr1), .wrapBottom(wb1), .wrapTop(wt1), .sideSetCount(sc1), .sideSetOpt(so1), .sideSetPindirs(sp1));

    PioProgramCfgIf progCfg0 (), progCfg1 ();
    PioClockCfgIf clkCfg0 (), clkCfg1 ();
    PioPinCfgIf pinCfg0 (), pinCfg1 ();
    PioShiftCfgIf shiftCfg0 (), shiftCfg1 ();
    PioRomConfig romCfg0 (.wrapBottom(wb0), .wrapTop(wt0), .sideSetCount(sc0), .sideSetOpt(so0), .sideSetPindirs(sp0),
                          .progCfg(progCfg0), .clkCfg(clkCfg0), .pinCfg(pinCfg0), .shiftCfg(shiftCfg0));
    PioRomConfig romCfg1 (.wrapBottom(wb1), .wrapTop(wt1), .sideSetCount(sc1), .sideSetOpt(so1), .sideSetPindirs(sp1),
                          .progCfg(progCfg1), .clkCfg(clkCfg1), .pinCfg(pinCfg1), .shiftCfg(shiftCfg1));

    PioPinsIf pins0 (), pins1 ();
    TxPortIf  tx0 (), tx1 ();
    RxPortIf  rx0 (), rx1 ();
    assign pins0.pinsIn = 0;
    assign pins1.pinsIn = 0;
    assign tx0.wrEn = 1'b0;  assign tx0.wrData = 0;
    assign tx1.wrEn = 1'b0;  assign tx1.wrData = 0;
    assign rx0.rdEn = rxRd[0];  assign rx1.rdEn = rxRd[1];
    assign rxEmpty  = {rx1.empty, rx0.empty};
    assign rxData0  = rx0.rdData;
    assign rxData1  = rx1.rdData;

    logic [7:0] set0, clr0, set1, clr1;
    PioEngine #(.SM_ID(0)) eng0 (
        .clk(clk), .rstN(rstN), .enable(en[0]), .instrAddr(addr0), .instr(instr0),
        .progCfg(progCfg0), .clkCfg(clkCfg0), .pinCfg(pinCfg0), .shiftCfg(shiftCfg0), .pins(pins0), .tx(tx0), .rx(rx0),
        .irqFlags(irq0), .irqClear(8'h00), .irqExtSet(set1), .irqExtClr(clr1), .irqSet(set0), .irqClr(clr0));
    PioEngine #(.SM_ID(1)) eng1 (
        .clk(clk), .rstN(rstN), .enable(en[1]), .instrAddr(addr1), .instr(instr1),
        .progCfg(progCfg1), .clkCfg(clkCfg1), .pinCfg(pinCfg1), .shiftCfg(shiftCfg1), .pins(pins1), .tx(tx1), .rx(rx1),
        .irqFlags(irq1), .irqClear(8'h00), .irqExtSet(set0), .irqExtClr(clr0), .irqSet(set1), .irqClr(clr1));
endmodule
