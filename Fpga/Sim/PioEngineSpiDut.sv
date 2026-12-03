// The design under test of the SPI test (PioEngineTb.cpp, function runSpi), with plain ports:
// a generic PioBlock with its program RAM, run against two behavioural SPI slaves (SpiSlaveModel,
// CPHA 0 and 1). The assembled SpiCpha0 / SpiCpha1 programs come from their generated ROM
// modules; the testbench reads them (romAddr in, instr0/1 and the wrap and side-set settings out)
// and writes them into the block's program RAM. Pins: MOSI = 0 (OUT), SCK = 1 (side-set),
// MISO = 2 (IN). The chip selects (csN, one per slave) come from the testbench.
`timescale 1ns/1ps
`default_nettype none

module PioEngineSpiDut (
    input  logic        clk,
    input  logic        rstN,
    // program sources
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  romAddr,
    output logic [15:0] instr0,
    output logic [15:0] instr1,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapB0,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapT0,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapB1,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapT1,
    output logic [2:0]  sideCount0,
    output logic [2:0]  sideCount1,
    output logic        sideOpt0,
    output logic        sideOpt1,
    output logic        sidePin0,
    output logic        sidePin1,
    // the block
    input  logic        enable,
    input  logic        progWrEn,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  progAddr,
    input  logic [15:0] progData,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapBottom,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapTop,
    input  logic [2:0]  sideSetCount,
    input  logic        sideSetOpt,
    input  logic        sideSetPindirs,
    input  logic [15:0] clkDivInt,
    input  logic        txWrEn,
    input  logic [31:0] txWrData,
    input  logic        rxRdEn,
    output logic        rxEmpty,
    output logic [31:0] rxData,
    // the bus and the slaves
    input  logic [1:0]  csN,
    output logic        sck,
    output logic        mosi,
    output logic        miso,
    output logic [31:0] slaveRx0,
    output logic [31:0] slaveRx1
);
    // ---------------------------------------------------------------- program sources
    SpiCpha0Rom rom0 (.addr(romAddr), .instr(instr0), .wrapBottom(wrapB0), .wrapTop(wrapT0),
                      .sideSetCount(sideCount0), .sideSetOpt(sideOpt0), .sideSetPindirs(sidePin0));
    SpiCpha1Rom rom1 (.addr(romAddr), .instr(instr1), .wrapBottom(wrapB1), .wrapTop(wrapT1),
                      .sideSetCount(sideCount1), .sideSetOpt(sideOpt1), .sideSetPindirs(sidePin1));

    // ---------------------------------------------------------------- the block
    logic [7:0] irqFlags;
    WritePortIf #(.ADDR_W(PioIsaPkg::PROG_ADDR_BITS), .DATA_W(16)) prog ();
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioPinsIf    pins ();
    TxPortIf     tx ();
    RxPortIf     rx ();

    assign prog.wrEn = progWrEn;  assign prog.addr = progAddr;  assign prog.data = progData;
    assign progCfg.wrapBottom = wrapBottom;  assign progCfg.wrapTop = wrapTop;
    assign progCfg.sideSetCount = sideSetCount;  assign progCfg.sideSetOpt = sideSetOpt;
    assign progCfg.sideSetPindirs = sideSetPindirs;

    // fixed settings of the SPI programs; wrap and side-set come from the loaded ROM
    assign clkCfg.clkDivInt = clkDivInt;  assign clkCfg.clkDivFrac = 0;
    assign pinCfg.inBase = 2;  assign pinCfg.outBase = 0;  assign pinCfg.outCount = 1;
    assign pinCfg.setBase = 0;  assign pinCfg.setCount = 0;
    assign pinCfg.sideBase = 1;  assign pinCfg.jmpPin = 0;
    assign shiftCfg.inShiftRight = 0;  assign shiftCfg.outShiftRight = 0;
    assign shiftCfg.autoPush = 1;  assign shiftCfg.autoPull = 1;
    assign shiftCfg.pushThresh = 8;  assign shiftCfg.pullThresh = 8;
    assign shiftCfg.statusSel = 0;  assign shiftCfg.statusN = 0;
    assign shiftCfg.crcReflected = 0;  assign shiftCfg.crcFeedIn = 0;  assign shiftCfg.crcFeedOut = 0;
    assign shiftCfg.crcPoly = 0;  assign shiftCfg.crcInit = 0;  assign shiftCfg.crcXorOut = 0;  assign shiftCfg.crcResidue = 0;
    assign pinCfg.pinsOutInit = 0;  assign pinCfg.pinsDirInit = 3;  assign pinCfg.padOeInvert = 0;
    assign tx.wrEn = txWrEn;  assign tx.wrData = txWrData;  assign rx.rdEn = rxRdEn;
    assign rxEmpty = rx.empty;
    assign rxData  = rx.rdData;

    assign mosi = pins.pinsDir[0] & pins.pinsOut[0];
    assign sck  = pins.pinsDir[1] & pins.pinsOut[1];
    logic [1:0] misoW;
    assign miso = csN[0] ? misoW[1] : misoW[0];
    assign pins.pinsIn = {29'(0), miso, sck, mosi};

    PioBlock block (
        .clk(clk), .rstN(rstN), .enable(enable), .prog(prog),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins),
        .tx(tx), .rx(rx), .irqFlags(irqFlags), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    // ---------------------------------------------------------------- slaves
    logic [31:0] slaveTx = 32'h5AC30F81;
    SpiSlaveModel #(.CPHA(0)) slave0 (.csN(csN[0]), .sck(sck), .mosi(mosi), .miso(misoW[0]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx0));
    SpiSlaveModel #(.CPHA(1)) slave1 (.csN(csN[1]), .sck(sck), .mosi(mosi), .miso(misoW[1]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx1));
endmodule
