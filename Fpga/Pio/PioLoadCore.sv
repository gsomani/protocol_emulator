// A PIO engine that a laptop controls entirely over UART:
//
//   uartRx -> HostUartRx -> FrameParser -+-> ProgramLoader -> program memory + PioConfigRegs + run
//                                        +-> DataPush      -> engine TX FIFO
//   uartTx <- HostUartTx <- HostResponder <- acknowledgements, engine RX FIFO
//
// No protocol is built in. A load frame stops the engine, writes the program and
// settings, and starts it when the checksum is good; data frames feed its TX
// FIFO; words it pushes to its RX FIFO come back as data frames; every host
// frame is acknowledged with a status code (see FrameParser, DataPush).
// Pads and the board top level are outside: pinsIn/pinsOut/pinsDir are the 32
// pad signals.
`default_nettype none

module PioLoadCore #(
    parameter int CLK_HZ       = 27_000_000,
    parameter int BAUD         = 115_200,
    parameter int TIMEOUT_CLKS = 270_000,      // abandon a frame that stalls this long
    parameter int FIFO_DEPTH   = 8             // engine FIFO depth, words (power of 2, at most 8)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    output logic        uartTx,

    // pads
    input  logic [31:0] pinsIn,
    output logic [31:0] pinsOut,
    output logic [31:0] pinsDir,
    output logic [7:0]  padOeInvert,       // pad n drives its output when pinsDir[n] is 0 (open drain)

    // status
    output logic        run,               // engine is running a loaded program
    output logic        byteValid,         // pulse: a byte arrived on uartRx
    output logic        frameOk,           // pulse: program loaded and started
    output logic        frameError,        // pulse: frame rejected (checksum, type, length, timeout)
    output logic        uartFrameError     // pulse: UART stop bit was low
);
    // ---------------------------------------------------------------- receive
    logic [7:0]  rxByte;
    HostUartRx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) uart (
        .clk(clk), .rstN(rstN), .rx(uartRx),
        .data(rxByte), .valid(byteValid), .frameError(uartFrameError));

    logic        frameStart, payloadValid, endOk, endBad;
    logic [7:0]  frameType, payloadByte;
    logic [5:0]  frameLen;
    logic [6:0]  payloadIdx;
    logic [2:0]  parseStatus;
    FrameParser #(.TIMEOUT_CLKS(TIMEOUT_CLKS), .MAX_DATA_WORDS(FIFO_DEPTH)) parser (
        .clk(clk), .rstN(rstN), .byteValid(byteValid), .byteData(rxByte),
        .frameStart(frameStart), .frameType(frameType), .frameLen(frameLen),
        .payloadValid(payloadValid), .payloadIdx(payloadIdx), .payloadByte(payloadByte),
        .endOk(endOk), .endBad(endBad), .status(parseStatus));
    assign frameError = endBad;

    // ---------------------------------------------------------------- program loading
    logic        cfgWrEn, ramWrEn;
    logic [4:0]  cfgAddr, ramWrAddr;
    logic [7:0]  cfgData;
    logic [15:0] ramWrData;
    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frameStart(frameStart), .frameType(frameType),
        .payloadValid(payloadValid), .payloadIdx(payloadIdx), .payloadByte(payloadByte), .endOk(endOk),
        .cfgWrEn(cfgWrEn), .cfgAddr(cfgAddr), .cfgData(cfgData),
        .ramWrEn(ramWrEn), .ramWrAddr(ramWrAddr), .ramWrData(ramWrData),
        .run(run), .loadOk(frameOk));

    logic [4:0]  wrapBottom, wrapTop, inBase, outBase, setBase, sideBase, jmpPin, pushThresh, pullThresh;
    logic [2:0]  sideSetCount, setCount;
    logic        sideSetOpt, sideSetPindirs, inShiftRight, outShiftRight, autoPush, autoPull, statusSel;
    logic [15:0] clkDivInt;
    logic [7:0]  clkDivFrac;
    logic [5:0]  outCount;
    logic [3:0]  statusN;
    logic [31:0] pinsOutInit, pinsDirInit;
    PioConfigRegs regs (
        .clk(clk), .rstN(rstN), .cfgWrEn(cfgWrEn), .cfgAddr(cfgAddr), .cfgData(cfgData),
        .wrapBottom(wrapBottom), .wrapTop(wrapTop), .sideSetCount(sideSetCount),
        .sideSetOpt(sideSetOpt), .sideSetPindirs(sideSetPindirs),
        .clkDivInt(clkDivInt), .clkDivFrac(clkDivFrac), .inBase(inBase), .outBase(outBase),
        .outCount(outCount), .setBase(setBase), .setCount(setCount), .sideBase(sideBase),
        .jmpPin(jmpPin), .inShiftRight(inShiftRight), .outShiftRight(outShiftRight),
        .autoPush(autoPush), .autoPull(autoPull), .pushThresh(pushThresh), .pullThresh(pullThresh),
        .statusSel(statusSel), .statusN(statusN), .pinsOutInit(pinsOutInit), .pinsDirInit(pinsDirInit),
        .padOeInvert(padOeInvert));

    // ---------------------------------------------------------------- engine and its data path
    logic        txWrEn, rxRdEn, rxEmpty, dataDone;
    logic [31:0] txWrData, rxRdData;
    logic [3:0]  txLevel, rxLevel;
    logic [2:0]  dataStatus;
    DataPush #(.DEPTH(FIFO_DEPTH)) push (
        .clk(clk), .rstN(rstN), .frameType(frameType), .frameLen(frameLen),
        .payloadValid(payloadValid), .payloadIdx(payloadIdx), .payloadByte(payloadByte), .endOk(endOk),
        .run(run), .txLevel(txLevel), .txWrEn(txWrEn), .txWrData(txWrData),
        .done(dataDone), .status(dataStatus));

    PioBlock #(.FIFO_DEPTH(FIFO_DEPTH)) block (
        .clk(clk), .rstN(rstN), .enable(run),
        .progWrEn(ramWrEn), .progWrAddr(ramWrAddr), .progWrData(ramWrData),
        .wrapBottom(wrapBottom), .wrapTop(wrapTop),
        .sideSetCount(sideSetCount), .sideSetOpt(sideSetOpt), .sideSetPindirs(sideSetPindirs),
        .clkDivInt(clkDivInt), .clkDivFrac(clkDivFrac),
        .inBase(inBase), .outBase(outBase), .outCount(outCount),
        .setBase(setBase), .setCount(setCount), .sideBase(sideBase), .jmpPin(jmpPin),
        .inShiftRight(inShiftRight), .outShiftRight(outShiftRight),
        .autoPush(autoPush), .autoPull(autoPull),
        .pushThresh(pushThresh), .pullThresh(pullThresh),
        .statusSel(statusSel), .statusN(statusN),
        .pinsIn(pinsIn), .pinsOutInit(pinsOutInit), .pinsDirInit(pinsDirInit),
        .pinsOut(pinsOut), .pinsDir(pinsDir),
        .txWrEn(txWrEn), .txWrData(txWrData), .txFull(), .txLevel(txLevel),
        .rxRdEn(rxRdEn), .rxRdData(rxRdData), .rxEmpty(rxEmpty), .rxLevel(rxLevel),
        .irqFlags(), .irqClear(8'd0));

    // ---------------------------------------------------------------- transmit
    // one acknowledgement per host frame: a rejected frame, a loaded program, or a data frame result
    logic       ackValid;
    logic [2:0] ackStatus;
    assign ackValid  = endBad || frameOk || dataDone;
    assign ackStatus = endBad ? parseStatus : (dataDone ? dataStatus : 0);

    logic [7:0] txByte;
    logic       txValid, txReady;
    HostResponder #(.MAX_WORDS(FIFO_DEPTH)) responder (
        .clk(clk), .rstN(rstN), .ackValid(ackValid), .ackStatus(ackStatus),
        .rxEmpty(rxEmpty), .rxLevel(rxLevel), .rxRdData(rxRdData), .rxRdEn(rxRdEn),
        .txByte(txByte), .txValid(txValid), .txReady(txReady));

    HostUartTx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) uartOut (
        .clk(clk), .rstN(rstN), .data(txByte), .valid(txValid), .ready(txReady), .tx(uartTx));
endmodule
