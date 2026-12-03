// The design under test of the CRC and XOR tests (PioEngineTb.cpp, function runCrc), with plain ports: five engines side by side, each with its own program and
// CRC settings, in the engine's CRC domain (TestCrcA: CRC-16/USB on OUT; TestCrcB: CRC-16/XMODEM on IN with a left shift; TestCrcC: CRC-5/USB; TestCrcD: odd parity; TestXor: the XOR instruction).
// The testbench enables the engines, writes their TX FIFOs, drains their RX FIFOs and reads what they pushed. The ports of the five engines are packed side by side:
// word g of txData and rxData is engine g (A to X), bit g of the one-bit ports.
`timescale 1ns/1ps
`default_nettype none

module PioEngineCrcDut (
    input  logic         clk,
    input  logic         rstN,
    input  logic [4:0]   en,
    input  logic [4:0]   txWr,
    input  logic [159:0] txData,
    input  logic [4:0]   rxRd,
    output logic [4:0]   rxEmpty,
    output logic [159:0] rxData,
    output logic [4:0]   txFull
);

    // ---- engine A: TestCrcA
    logic [4:0]  addrA;  logic [15:0] instrA;
    logic [4:0]  wbA, wtA;  logic [2:0] scA;  logic soA, spA;
    TestCrcARom romA(.addr(addrA), .instr(instrA), .wrapBottom(wbA), .wrapTop(wtA), .sideSetCount(scA), .sideSetOpt(soA), .sideSetPindirs(spA));
    PioProgramCfgIf progCfgA ();  PioClockCfgIf clkCfgA ();  PioPinCfgIf pinCfgA ();  PioShiftCfgIf shiftCfgA ();
    PioRomConfig #(.CRC_REFLECTED(1'b1), .CRC_FEED_IN(1'b1), .CRC_FEED_OUT(1'b1), .CRC_POLY(32'h80050000), .CRC_INIT(32'hFFFF0000), .CRC_XOR_OUT(32'hFFFF0000), .CRC_RESIDUE(32'h800D0000), .STATUS_SEL(2'd2), .AUTO_PULL(1'b1)) romCfgA (
        .wrapBottom(wbA), .wrapTop(wtA), .sideSetCount(scA), .sideSetOpt(soA), .sideSetPindirs(spA),
        .progCfg(progCfgA), .clkCfg(clkCfgA), .pinCfg(pinCfgA), .shiftCfg(shiftCfgA));
    PioPinsIf pinsA ();  TxPortIf txA ();  RxPortIf rxA ();
    logic [7:0] irqA;
    assign pinsA.pinsIn = 32'h0000_00A5;
    assign txA.wrEn = txWr[0];  assign txA.wrData = txData[0 +: 32];
    assign rxA.rdEn = rxRd[0];
    assign rxEmpty[0] = rxA.empty;  assign rxData[0 +: 32] = rxA.rdData;  assign txFull[0] = txA.full;
    PioEngine #(.SM_ID(0), .FIFO_DEPTH(16)) engA (
        .clk(clk), .rstN(rstN), .enable(en[0]), .instrAddr(addrA), .instr(instrA),
        .progCfg(progCfgA), .clkCfg(clkCfgA), .pinCfg(pinCfgA), .shiftCfg(shiftCfgA), .pins(pinsA), .tx(txA), .rx(rxA),
        .irqFlags(irqA), .irqClear(8'h00), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    // ---- engine B: TestCrcB
    logic [4:0]  addrB;  logic [15:0] instrB;
    logic [4:0]  wbB, wtB;  logic [2:0] scB;  logic soB, spB;
    TestCrcBRom romB(.addr(addrB), .instr(instrB), .wrapBottom(wbB), .wrapTop(wtB), .sideSetCount(scB), .sideSetOpt(soB), .sideSetPindirs(spB));
    PioProgramCfgIf progCfgB ();  PioClockCfgIf clkCfgB ();  PioPinCfgIf pinCfgB ();  PioShiftCfgIf shiftCfgB ();
    PioRomConfig #(.CRC_REFLECTED(1'b0), .CRC_FEED_IN(1'b1), .CRC_FEED_OUT(1'b0), .CRC_POLY(32'h10210000), .CRC_INIT(32'h0), .CRC_XOR_OUT(32'h0), .CRC_RESIDUE(32'h0), .STATUS_SEL(2'd2), .IN_SHIFT_RIGHT(1'b0)) romCfgB (
        .wrapBottom(wbB), .wrapTop(wtB), .sideSetCount(scB), .sideSetOpt(soB), .sideSetPindirs(spB),
        .progCfg(progCfgB), .clkCfg(clkCfgB), .pinCfg(pinCfgB), .shiftCfg(shiftCfgB));
    PioPinsIf pinsB ();  TxPortIf txB ();  RxPortIf rxB ();
    logic [7:0] irqB;
    assign pinsB.pinsIn = 32'h0000_00A5;
    assign txB.wrEn = txWr[1];  assign txB.wrData = txData[32 +: 32];
    assign rxB.rdEn = rxRd[1];
    assign rxEmpty[1] = rxB.empty;  assign rxData[32 +: 32] = rxB.rdData;  assign txFull[1] = txB.full;
    PioEngine #(.SM_ID(0), .FIFO_DEPTH(16)) engB (
        .clk(clk), .rstN(rstN), .enable(en[1]), .instrAddr(addrB), .instr(instrB),
        .progCfg(progCfgB), .clkCfg(clkCfgB), .pinCfg(pinCfgB), .shiftCfg(shiftCfgB), .pins(pinsB), .tx(txB), .rx(rxB),
        .irqFlags(irqB), .irqClear(8'h00), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    // ---- engine C: TestCrcC
    logic [4:0]  addrC;  logic [15:0] instrC;
    logic [4:0]  wbC, wtC;  logic [2:0] scC;  logic soC, spC;
    TestCrcCRom romC(.addr(addrC), .instr(instrC), .wrapBottom(wbC), .wrapTop(wtC), .sideSetCount(scC), .sideSetOpt(soC), .sideSetPindirs(spC));
    PioProgramCfgIf progCfgC ();  PioClockCfgIf clkCfgC ();  PioPinCfgIf pinCfgC ();  PioShiftCfgIf shiftCfgC ();
    PioRomConfig #(.CRC_REFLECTED(1'b1), .CRC_FEED_IN(1'b0), .CRC_FEED_OUT(1'b1), .CRC_POLY(32'h28000000), .CRC_INIT(32'hF8000000), .CRC_XOR_OUT(32'hF8000000), .CRC_RESIDUE(32'h60000000), .STATUS_SEL(2'd2)) romCfgC (
        .wrapBottom(wbC), .wrapTop(wtC), .sideSetCount(scC), .sideSetOpt(soC), .sideSetPindirs(spC),
        .progCfg(progCfgC), .clkCfg(clkCfgC), .pinCfg(pinCfgC), .shiftCfg(shiftCfgC));
    PioPinsIf pinsC ();  TxPortIf txC ();  RxPortIf rxC ();
    logic [7:0] irqC;
    assign pinsC.pinsIn = 32'h0000_00A5;
    assign txC.wrEn = txWr[2];  assign txC.wrData = txData[64 +: 32];
    assign rxC.rdEn = rxRd[2];
    assign rxEmpty[2] = rxC.empty;  assign rxData[64 +: 32] = rxC.rdData;  assign txFull[2] = txC.full;
    PioEngine #(.SM_ID(0), .FIFO_DEPTH(16)) engC (
        .clk(clk), .rstN(rstN), .enable(en[2]), .instrAddr(addrC), .instr(instrC),
        .progCfg(progCfgC), .clkCfg(clkCfgC), .pinCfg(pinCfgC), .shiftCfg(shiftCfgC), .pins(pinsC), .tx(txC), .rx(rxC),
        .irqFlags(irqC), .irqClear(8'h00), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    // ---- engine D: TestCrcD
    logic [4:0]  addrD;  logic [15:0] instrD;
    logic [4:0]  wbD, wtD;  logic [2:0] scD;  logic soD, spD;
    TestCrcDRom romD(.addr(addrD), .instr(instrD), .wrapBottom(wbD), .wrapTop(wtD), .sideSetCount(scD), .sideSetOpt(soD), .sideSetPindirs(spD));
    PioProgramCfgIf progCfgD ();  PioClockCfgIf clkCfgD ();  PioPinCfgIf pinCfgD ();  PioShiftCfgIf shiftCfgD ();
    PioRomConfig #(.CRC_REFLECTED(1'b1), .CRC_FEED_IN(1'b0), .CRC_FEED_OUT(1'b1), .CRC_POLY(32'h80000000), .CRC_INIT(32'h0), .CRC_XOR_OUT(32'h80000000), .CRC_RESIDUE(32'h0)) romCfgD (
        .wrapBottom(wbD), .wrapTop(wtD), .sideSetCount(scD), .sideSetOpt(soD), .sideSetPindirs(spD),
        .progCfg(progCfgD), .clkCfg(clkCfgD), .pinCfg(pinCfgD), .shiftCfg(shiftCfgD));
    PioPinsIf pinsD ();  TxPortIf txD ();  RxPortIf rxD ();
    logic [7:0] irqD;
    assign pinsD.pinsIn = 32'h0000_00A5;
    assign txD.wrEn = txWr[3];  assign txD.wrData = txData[96 +: 32];
    assign rxD.rdEn = rxRd[3];
    assign rxEmpty[3] = rxD.empty;  assign rxData[96 +: 32] = rxD.rdData;  assign txFull[3] = txD.full;
    PioEngine #(.SM_ID(0), .FIFO_DEPTH(16)) engD (
        .clk(clk), .rstN(rstN), .enable(en[3]), .instrAddr(addrD), .instr(instrD),
        .progCfg(progCfgD), .clkCfg(clkCfgD), .pinCfg(pinCfgD), .shiftCfg(shiftCfgD), .pins(pinsD), .tx(txD), .rx(rxD),
        .irqFlags(irqD), .irqClear(8'h00), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    // ---- engine X: TestXor
    logic [4:0]  addrX;  logic [15:0] instrX;
    logic [4:0]  wbX, wtX;  logic [2:0] scX;  logic soX, spX;
    TestXorRom romX(.addr(addrX), .instr(instrX), .wrapBottom(wbX), .wrapTop(wtX), .sideSetCount(scX), .sideSetOpt(soX), .sideSetPindirs(spX));
    PioProgramCfgIf progCfgX ();  PioClockCfgIf clkCfgX ();  PioPinCfgIf pinCfgX ();  PioShiftCfgIf shiftCfgX ();
    PioRomConfig #(.PUSH_THRESH(16)) romCfgX (
        .wrapBottom(wbX), .wrapTop(wtX), .sideSetCount(scX), .sideSetOpt(soX), .sideSetPindirs(spX),
        .progCfg(progCfgX), .clkCfg(clkCfgX), .pinCfg(pinCfgX), .shiftCfg(shiftCfgX));
    PioPinsIf pinsX ();  TxPortIf txX ();  RxPortIf rxX ();
    logic [7:0] irqX;
    assign pinsX.pinsIn = 32'h0000_00A5;
    assign txX.wrEn = txWr[4];  assign txX.wrData = txData[128 +: 32];
    assign rxX.rdEn = rxRd[4];
    assign rxEmpty[4] = rxX.empty;  assign rxData[128 +: 32] = rxX.rdData;  assign txFull[4] = txX.full;
    PioEngine #(.SM_ID(0), .FIFO_DEPTH(16)) engX (
        .clk(clk), .rstN(rstN), .enable(en[4]), .instrAddr(addrX), .instr(instrX),
        .progCfg(progCfgX), .clkCfg(clkCfgX), .pinCfg(pinCfgX), .shiftCfg(shiftCfgX), .pins(pinsX), .tx(txX), .rx(rxX),
        .irqFlags(irqX), .irqClear(8'h00), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());
endmodule
