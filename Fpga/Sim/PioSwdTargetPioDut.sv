// The master side of PioSwdDut (PioLoadCore + PioPads, SWCLK pad 0 and SWDIO pad 1, a pulled-up bus) against the
// Pico's PIO SWD target emulator: the target is a PioBlock that runs Pico/src/PioPrograms/SwdTarget.pio (the
// assembled SwdTargetRom, written into the block's program RAM by the testbench), with pins mapped as on the Pico
// (SWCLK = GPIO 16, SWDIO = GPIO 18, both the IN and the OUT pin), and a small behavioural stand-in for core 1
// that serves the block's FIFOs: for every RX word (the SWDIO sample of a rising edge) it waits CPU_LATENCY clocks,
// steps a SwdTargetModel (the debug port of the other testbench) with that sample and pushes what the model
// drives after the edge. The top level of the C++ testbench PioSwdTargetPioTb.cpp. bus[0] is SWCLK, bus[1] SWDIO.
`timescale 1ns/1ps
`default_nettype none

module PioSwdTargetPioDut #(
    parameter bit PROG_SRAM = 1'b0,      // program memories in SRAM macros (the *SramTb builds set it)
    parameter int CPU_LATENCY = 6          // clocks between the RX word and the step of the target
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
    output logic [1:0]  busValue,
    output logic        respValid,
    output logic [7:0]  respData,
    output logic        respErr,
    output logic        uartFrameError,
    // the debug port
    output logic [31:0] resetCount,
    output logic [31:0] badRequestCount,
    output logic [31:0] tselCount,
    output logic        selected,
    output logic [31:0] requestCount,
    output logic [31:0] waitCount,
    output logic [31:0] okCount,
    output logic [31:0] dataParityErrors,
    output logic [31:0] ctrlStat,
    output logic [31:0] select,
    output logic [31:0] lastWriteData
);
    // ---------------------------------------------------------------- the master
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    tri1 [1:0] bus;                       // bus[0] = SWCLK, bus[1] = SWDIO
    PioPads #(.N_PADS(2)) pads (
        .pad(bus), .enable(run), .oeInvert(padOeInvert[1:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

    PioLoadCore #(.PROG_SRAM(PROG_SRAM)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));
    assign busValue = bus;

    // ---------------------------------------------------------------- the target: SwdTarget.pio in a PioBlock
    SwdTargetRom rom (.addr(romAddr), .instr(instr), .wrapBottom(wrapBottomRom), .wrapTop(wrapTopRom),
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
    assign pinCfg.inBase = 18;  assign pinCfg.outBase = 18;  assign pinCfg.outCount = 1;
    assign pinCfg.setBase = 0;  assign pinCfg.setCount = 0;  assign pinCfg.sideBase = 0;  assign pinCfg.jmpPin = 0;
    assign shiftCfg.inShiftRight = 1;  assign shiftCfg.outShiftRight = 1;
    assign shiftCfg.autoPush = 1;  assign shiftCfg.autoPull = 0;
    assign shiftCfg.pushThresh = 1;  assign shiftCfg.pullThresh = 32;
    assign shiftCfg.statusSel = 0;  assign shiftCfg.statusN = 0;
    assign shiftCfg.crcReflected = 0;  assign shiftCfg.crcFeedIn = 0;  assign shiftCfg.crcFeedOut = 0;
    assign shiftCfg.crcPoly = 0;  assign shiftCfg.crcInit = 0;  assign shiftCfg.crcXorOut = 0;  assign shiftCfg.crcResidue = 0;
    assign pinCfg.pinsOutInit = 0;  assign pinCfg.pinsDirInit = 0;  assign pinCfg.padOeInvert = 0;

    // the Pico's pins: SWCLK GPIO 16 and SWDIO GPIO 18 in; SWDIO is also driven while its direction bit is set
    logic [31:0] targetIn;
    always_comb begin
        targetIn     = 32'(0);
        targetIn[16] = bus[0];
        targetIn[18] = bus[1];
    end
    assign tpins.pinsIn = targetIn;
    assign bus[1] = tpins.pinsDir[18] ? tpins.pinsOut[18] : 1'bz;

    PioBlock block (
        .clk(clk), .rstN(rstN), .enable(enable), .prog(prog),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(tpins),
        .tx(tx), .rx(rx), .irqFlags(irqFlags), .irqClear(8'(0)), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());

    // ---------------------------------------------------------------- core 1: the target, one step per RX word
    // The debug port is SwdTargetModel, stepped by a pulse on its own SWCLK with the sample on its SWDIO (the model
    // drives its own bit after the edge, 1 ns later; the sample is only fed while it does not drive). The TX word is
    // {drive, level}: bit 1 = SWDIO driven, bit 0 = level. The stand-in takes three clocks plus CPU_LATENCY from the
    // RX word to the TX word.
    reg          modelClk = 1'b0;
    wire         modelSwdio;
    logic [31:0] cpuWord;                  // the RX word being served: the sample is in bit 31
    SwdTargetModel #(.WAIT_FIRST(1)) target (.swclk(modelClk), .swdio(modelSwdio));
    assign modelSwdio = target.driveEn ? 1'bz : cpuWord[31];

    typedef enum logic [1:0] {C_IDLE, C_WAIT, C_RISE, C_PUSH} cpuState_t;
    cpuState_t   cpuState = C_IDLE;
    int          cpuCount;
    logic        txWrEn;
    logic [31:0] txWrData;
    logic        rxRdEn;
    assign tx.wrEn = txWrEn;  assign tx.wrData = txWrData;  assign rx.rdEn = rxRdEn;

    always @(posedge clk) begin
        txWrEn <= 1'b0;
        rxRdEn <= 1'b0;
        if (!rstN) cpuState <= C_IDLE;
        else case (cpuState)
            C_IDLE: if (enable && !rx.empty && !rxRdEn) begin
                cpuWord <= rx.rdData;  rxRdEn <= 1'b1;  cpuCount <= CPU_LATENCY;  cpuState <= C_WAIT;
            end
            C_WAIT: if (cpuCount <= 1) cpuState <= C_RISE; else cpuCount <= cpuCount - 1;
            C_RISE: begin modelClk <= 1'b1;  cpuState <= C_PUSH; end           // the rising edge: the model takes the sample
            C_PUSH: begin                                                        // the model has driven its answer by now
                modelClk <= 1'b0;
                txWrData <= {30'(0), target.driveEn, target.driveVal};  txWrEn <= 1'b1;  cpuState <= C_IDLE;
            end
            default: cpuState <= C_IDLE;
        endcase
    end

    assign resetCount       = 32'(target.resetCount);
    assign badRequestCount  = 32'(target.badRequestCount);
    assign tselCount        = 32'(target.tselCount);
    assign selected         = target.selected;
    assign requestCount     = 32'(target.requestCount);
    assign waitCount        = 32'(target.waitCount);
    assign okCount          = 32'(target.okCount);
    assign dataParityErrors = 32'(target.dataParityErrors);
    assign ctrlStat         = target.ctrlStat;
    assign select           = target.select;
    assign lastWriteData    = target.lastWriteData;
endmodule
