// The master side of PioJtagDut (PioLoadCore + PioPads on TCK pad 0, TDI pad 1, TMS pad 2, TDO pad 3) against
// the Pico's PIO TAP emulator: the target is a PioBlock that runs Pico/src/PioPrograms/JtagTap.pio (the
// assembled JtagTapRom, written into the block's program RAM by the testbench), with pins mapped as on the
// Pico (TCK = GPIO 16, TDI and TMS = the IN pins GPIO 18 and 19, TDO = the OUT pin GPIO 20). The block's FIFOs are
// brought out (txWrEn/txWrData, rxRdEn/rxEmpty/rxData): the C++ testbench PioJtagTapPioTb.cpp, whose top level this
// is, plays core 1 on them with a JtagTapModel (JtagTapModel.h) and decodes uartTx.
`timescale 1ns/1ps
`default_nettype none

module PioJtagTapPioDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    // the target block's program
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  romAddr,
    output logic [15:0] instr,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapBottomRom,
    output logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapTopRom,
    input  logic        enable,
    input  logic        progWrEn,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  progAddr,
    input  logic [15:0] progData,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapBottom,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapTop,
    // the bus and the master
    output logic        uartTx,
    output logic        run,
    output logic [3:0]  busValue,
    output logic        uartFrameError,
    // the target block's FIFOs, served by the testbench
    input  logic        txWrEn,
    input  logic [31:0] txWrData,
    input  logic        rxRdEn,
    output logic        rxEmpty,
    output logic [31:0] rxData
);
    // ---------------------------------------------------------------- the master
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    tri1 [3:0] bus;                       // bus[0] = TCK, bus[1] = TDI, bus[2] = TMS, bus[3] = TDO
    PioPads #(.N_PADS(4)) pads (
        .pad(bus), .enable(run), .oeInvert(padOeInvert[3:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

    PioLoadCore #(.PROG_SRAM(PROG_SRAM)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));
    assign busValue = bus;

    // ---------------------------------------------------------------- the target: JtagTap.pio in a PioBlock
    JtagTapRom rom (.addr(romAddr), .instr(instr), .wrapBottom(wrapBottomRom), .wrapTop(wrapTopRom),
                    .sideSetCount(), .sideSetOpt(), .sideSetPindirs());

    logic [7:0] irqFlags;
    WritePortIf #(.ADDR_W(PioIsaPkg::PROG_ADDR_BITS), .DATA_W(16)) prog ();
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioPinsIf    tpins ();
    TxPortIf     tx ();
    RxPortIf     rx ();

    assign prog.wrEn = progWrEn;  assign prog.addr = progAddr;  assign prog.data = progData;
    assign progCfg.wrapBottom = wrapBottom;  assign progCfg.wrapTop = wrapTop;
    assign progCfg.sideSetCount = 0;  assign progCfg.sideSetOpt = 0;  assign progCfg.sideSetPindirs = 0;
    assign clkCfg.clkDivInt = 1;  assign clkCfg.clkDivFrac = 0;
    assign pinCfg.inBase = 18;  assign pinCfg.outBase = 20;  assign pinCfg.outCount = 1;
    assign pinCfg.setBase = 0;  assign pinCfg.setCount = 0;  assign pinCfg.sideBase = 0;  assign pinCfg.jmpPin = 0;
    assign shiftCfg.inShiftRight = 1;  assign shiftCfg.outShiftRight = 1;
    assign shiftCfg.autoPush = 1;  assign shiftCfg.autoPull = 0;
    assign shiftCfg.pushThresh = 2;  assign shiftCfg.pullThresh = 32;
    assign shiftCfg.statusSel = 0;  assign shiftCfg.statusN = 0;
    assign shiftCfg.crcReflected = 0;  assign shiftCfg.crcFeedIn = 0;  assign shiftCfg.crcFeedOut = 0;
    assign shiftCfg.crcPoly = 0;  assign shiftCfg.crcInit = 0;  assign shiftCfg.crcXorOut = 0;  assign shiftCfg.crcResidue = 0;
    assign pinCfg.pinsOutInit = 0;  assign pinCfg.pinsDirInit = 0;  assign pinCfg.padOeInvert = 0;

    // the Pico's pins: TCK GPIO 16, TDI GPIO 18, TMS GPIO 19 in; TDO GPIO 20 out (driven only while its direction bit is set)
    logic [31:0] targetIn;
    always_comb begin
        targetIn     = 32'(0);
        targetIn[16] = bus[0];
        targetIn[18] = bus[1];
        targetIn[19] = bus[2];
    end
    assign tpins.pinsIn = targetIn;
    assign bus[3] = tpins.pinsDir[20] ? tpins.pinsOut[20] : 1'bz;

    PioBlock block (
        .clk(clk), .rstN(rstN), .enable(enable), .prog(prog),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(tpins),
        .tx(tx), .rx(rx), .irqFlags(irqFlags), .irqClear(8'(0)), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    assign tx.wrEn = txWrEn;  assign tx.wrData = txWrData;  assign rx.rdEn = rxRdEn;
    assign rxEmpty = rx.empty;
    assign rxData  = rx.rdData;
endmodule
