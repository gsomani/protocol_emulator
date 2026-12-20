// The master side of PioJtagTb or PioSwdTb (PioLoadCoreDut: PioLoadCore + PioPads on N_PADS pulled-up pads) against one of the
// Pico's PIO target emulators: the target is a PioBlock that runs the Pico's program (JtagTap.pio or SwdTarget.pio, the
// assembled program written into the block's program RAM by the testbench), with pins mapped as on the Pico:
//   pad 0 is GPIO 16, pad k >= 1 is GPIO 17 + k; the IN pins start at GPIO 18 and the one OUT pin is the last pad's GPIO.
//   JTAG (N_PADS = 4, PUSH_THRESH = 2): TCK GPIO 16, TDI and TMS GPIO 18 and 19 in, TDO GPIO 20 out.
//   SWD  (N_PADS = 2, PUSH_THRESH = 1): SWCLK GPIO 16, SWDIO GPIO 18 in and out.
// The target drives its pad only while its direction bit is set. The block's FIFOs are brought out (txWrEn/txWrData,
// rxRdEn/rxEmpty/rxData): the C++ testbench (PioJtagTapPioTb.cpp, PioSwdTargetPioTb.cpp) plays core 1 on them with a
// JtagTapModel or SwdTargetModel and decodes uartTx.
`timescale 1ns/1ps
`default_nettype none

module PioPicoTargetDut #(
    parameter bit PROG_SRAM   = 1'b0,    // program memories in SRAM macros (the *SramTb builds set it)
    parameter bit FIFO_SRAM   = 1'b0,    // the chip's memories and sizes, set by the Makefile (chipTbVars) and passed on to PioLoadCoreDut
    parameter bit RX_FIFO_SRAM = FIFO_SRAM,
    parameter int CLK_HZ          = 30_000_000,
    parameter int BAUD            = 115_200,
    parameter int FIFO_DEPTH      = 512,
    parameter int MAX_FRAME_WORDS = 64,
    parameter int RX_FIFO_DEPTH   = FIFO_DEPTH,
    parameter int N_PADS      = 2,       // 2 to 4: the pads of the bus
    parameter int PUSH_THRESH = 1        // the target's autopush threshold (bits per RX word)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    // the target block's program (written by the testbench from Build/<Name>.hex and .json)
    input  logic        enable,
    input  logic        progWrEn,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  progAddr,
    input  logic [15:0] progData,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapBottom,
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  wrapTop,
    // the bus and the master
    output logic        uartTx,
    output logic        run,
    output logic [N_PADS-1:0] busValue,
    output logic        uartFrameError,
    output logic [N_PADS-1:0] padOeInvertOut,
    // the target block's FIFOs, served by the testbench
    input  logic        txWrEn,
    input  logic [31:0] txWrData,
    input  logic        rxRdEn,
    output logic        rxEmpty,
    output logic [31:0] rxData
);
    localparam int OUT_PAD = N_PADS - 1;
    localparam int OUT_PIN = 17 + OUT_PAD;

    // ---------------------------------------------------------------- the master
    // the bus: the master's pads, pulled up; the target drives the last pad as the device
    logic [N_PADS-1:0] bus, targetOe, targetOut;
    PioLoadCoreDut #(.PROG_SRAM(PROG_SRAM), .FIFO_SRAM(FIFO_SRAM), .RX_FIFO_SRAM(RX_FIFO_SRAM), .CLK_HZ(CLK_HZ), .BAUD(BAUD), .FIFO_DEPTH(FIFO_DEPTH),
                         .MAX_FRAME_WORDS(MAX_FRAME_WORDS), .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .N_PADS(N_PADS)) master (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .devOe(targetOe), .devOut(targetOut),
        .uartTx(uartTx), .run(run), .uartFrameError(uartFrameError), .busValue(bus), .hostOe(), .padOeInvertOut(padOeInvertOut));
    assign busValue = bus;

    // ---------------------------------------------------------------- the target: the Pico's program in a PioBlock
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
    assign progCfg.sideSetCount = 0;  assign progCfg.sideSetOpt = 0;  assign progCfg.sideSetPindirs = 0;  assign progCfg.relativeJumps = 0;
    assign clkCfg.clkDivInt = 1;  assign clkCfg.clkDivFrac = 0;
    assign pinCfg.inBase = 18;  assign pinCfg.outBase = OUT_PIN;  assign pinCfg.outCount = 1;
    assign pinCfg.setBase = 0;  assign pinCfg.setCount = 0;  assign pinCfg.sideBase = 0;  assign pinCfg.jmpPin = 0;
    assign shiftCfg.inShiftRight = 1;  assign shiftCfg.outShiftRight = 1;
    assign shiftCfg.autoPush = 1;  assign shiftCfg.autoPull = 0;
    assign shiftCfg.pushThresh = PUSH_THRESH;  assign shiftCfg.pullThresh = 32;
    assign shiftCfg.statusSel = 0;  assign shiftCfg.statusN = 0;
    assign shiftCfg.joinRx = 1'b0;                // the FIFOs as they are (the join is PioEngineTb's)
    assign shiftCfg.crcReflected = 0;  assign shiftCfg.crcFeedIn = 0;  assign shiftCfg.crcFeedOut = 0;
    assign shiftCfg.crcPoly = 0;  assign shiftCfg.crcInit = 0;  assign shiftCfg.crcXorOut = 0;  assign shiftCfg.crcResidue = 0;
    assign pinCfg.pinsOutInit = 0;  assign pinCfg.pinsDirInit = 0;  assign pinCfg.padOeInvert = 0;

    // the Pico's pins: every pad is read at its GPIO; the last one is also driven from OUT_PIN
    logic [31:0] targetIn;
    always_comb begin
        targetIn     = 32'(0);
        targetIn[16] = bus[0];
        for (int k = 1; k < N_PADS; k++) targetIn[17 + k] = bus[k];
    end
    assign tpins.pinsIn = targetIn;
    assign targetOe  = N_PADS'(tpins.pinsDir[OUT_PIN]) << OUT_PAD;
    assign targetOut = N_PADS'(tpins.pinsOut[OUT_PIN]) << OUT_PAD;

    PioBlock block (
        .clk(clk), .rstN(rstN), .enable(enable), .prog(prog),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(tpins),
        .tx(tx), .rx(rx), .irqFlags(irqFlags), .irqClear(8'(0)), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    assign tx.wrEn = txWrEn;  assign tx.wrData = txWrData;  assign tx.commit = 1'b0;  assign tx.drop = 1'b0;  assign rx.rdEn = rxRdEn;
    assign rxEmpty = rx.empty;
    assign rxData  = rx.rdData;
endmodule
