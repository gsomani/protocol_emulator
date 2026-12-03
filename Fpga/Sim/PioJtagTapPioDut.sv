// The master side of PioJtagDut (PioLoadCore + PioPads on TCK pad 0, TDI pad 1, TMS pad 2, TDO pad 3) against
// the Pico's PIO TAP emulator: the target is a PioBlock that runs Pico/src/PioPrograms/JtagTap.pio (the
// assembled JtagTapRom, written into the block's program RAM by the testbench), with pins mapped as on the
// Pico (TCK = GPIO 16, TDI and TMS = the IN pins GPIO 18 and 19, TDO = the OUT pin GPIO 20), and a small
// behavioural stand-in for core 1 that serves the block's FIFOs: for every RX word (TDI and TMS of a rising
// edge) it waits CPU_LATENCY clocks, steps a JtagTapModel (the TAP of the other testbench) and pushes the TDO word
// for the next falling edge. The top level of the C++ testbench PioJtagTapPioTb.cpp.
`timescale 1ns/1ps
`default_nettype none

module PioJtagTapPioDut #(
    parameter bit PROG_SRAM = 1'b0,      // program memories in SRAM macros (the *SramTb builds set it)
    parameter int CPU_LATENCY = 6          // clocks between the RX word and the step of the TAP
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
    output logic        respValid,
    output logic [7:0]  respData,
    output logic        respErr,
    output logic        uartFrameError,
    // the TAP
    output logic [31:0] clockCount,
    output logic [31:0] resetCount,
    output logic [31:0] irScans,
    output logic [31:0] drScans,
    output logic [31:0] irBits,
    output logic [31:0] drBits,
    output logic [3:0]  lastIr,
    output logic [31:0] user,
    output logic [31:0] lastUserWrite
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

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));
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

    // ---------------------------------------------------------------- core 1: the TAP, one step per RX word
    // The TAP is JtagTapModel, stepped by a pulse on its own TCK (high with TDI and TMS set, then low: the
    // low edge updates its TDO). The TX word is {drive, level}: bit 1 = TDO enabled, bit 0 = level.
    reg  modelTck = 1'b0, modelTdi = 1'b0, modelTms = 1'b0;
    wire modelTdo;
    JtagTapModel tap (.tck(modelTck), .tdi(modelTdi), .tms(modelTms), .tdo(modelTdo));

    typedef enum logic [2:0] {C_INIT, C_IDLE, C_WAIT, C_RISE, C_FALL, C_PUSH} cpuState_t;
    cpuState_t cpuState = C_INIT;
    logic [31:0] cpuWord;
    int          cpuCount;
    logic        txWrEn;
    logic [31:0] txWrData;
    logic        rxRdEn;
    logic        txPending = 1'b0;
    assign tx.wrEn = txWrEn;  assign tx.wrData = txWrData;  assign rx.rdEn = rxRdEn;

    always @(posedge clk) begin
        txWrEn <= 1'b0;
        rxRdEn <= 1'b0;
        if (!rstN) cpuState <= C_INIT;
        else case (cpuState)
            C_INIT: if (enable) begin             // the first falling edge needs a word already: TDO released
                txWrData <= 32'(0);  txWrEn <= 1'b1;  cpuState <= C_IDLE;
            end
            C_IDLE: if (!rx.empty && !rxRdEn) begin
                cpuWord <= rx.rdData;  rxRdEn <= 1'b1;  cpuCount <= CPU_LATENCY;  cpuState <= C_WAIT;
            end
            C_WAIT: if (cpuCount <= 1) cpuState <= C_RISE; else cpuCount <= cpuCount - 1;
            C_RISE: begin
                modelTdi <= cpuWord[30];  modelTms <= cpuWord[31];  cpuState <= C_FALL;
            end
            C_FALL: begin modelTck <= 1'b1;  cpuState <= C_PUSH; end         // rising edge: the TAP takes the clock
            C_PUSH: begin
                modelTck <= 1'b0;                                              // falling edge: its TDO updates
                cpuState <= C_IDLE;
                txPending <= 1'b1;
            end
            default: cpuState <= C_INIT;
        endcase
        // the word for the next falling edge, one clock after the model's TDO has updated
        if (txPending && !txWrEn && cpuState == C_IDLE) begin
            txWrData <= {30'(0), tap.tdoEnable, tap.tdoValue};  txWrEn <= 1'b1;  txPending <= 1'b0;
        end
    end
    assign clockCount    = 32'(tap.clockCount);
    assign resetCount    = 32'(tap.resetCount);
    assign irScans       = 32'(tap.irScans);
    assign drScans       = 32'(tap.drScans);
    assign irBits        = 32'(tap.irBits);
    assign drBits        = 32'(tap.drBits);
    assign lastIr        = tap.lastIr;
    assign user          = tap.user;
    assign lastUserWrite = tap.lastUserWrite;
endmodule
