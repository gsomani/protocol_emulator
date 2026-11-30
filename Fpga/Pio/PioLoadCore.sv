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
// Pads and the board top level are outside: the PioPinsIf carries the 32 pad
// signals, and `padOeInvert` says which pads have an inverted output enable.
`default_nettype none

module PioLoadCore #(
    parameter int CLK_HZ       = 27_000_000,
    parameter int BAUD         = 115_200,
    parameter int TIMEOUT_CLKS = 270_000,      // abandon a frame that stalls this long
    parameter int FIFO_DEPTH   = 512,          // engine FIFO depth, words, TX and RX (power of 2, at most 512; block RAM from 64)
    parameter int MAX_FRAME_WORDS = 64         // words in a data frame, both ways (at most 64, and at most FIFO_DEPTH)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    output logic        uartTx,

    PioPinsIf.engine    pins,              // pads
    output logic [7:0]  padOeInvert,       // pad n drives its output when pinsDir[n] is 0 (open drain)

    // status
    output logic        run,               // engine is running a loaded program
    output logic        byteValid,         // pulse: a byte arrived on uartRx
    output logic        frameOk,           // pulse: program loaded and started
    output logic        frameError,        // pulse: frame rejected (checksum, type, length, timeout)
    output logic        uartFrameError     // pulse: UART stop bit was low
);
    // ---------------------------------------------------------------- receive
    ByteStreamIf rxBytes ();
    HostUartRx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) uart (
        .clk(clk), .rstN(rstN), .rx(uartRx), .bytes(rxBytes), .frameError(uartFrameError));
    assign byteValid = rxBytes.valid;

    FrameIf frame ();
    FrameParser #(.TIMEOUT_CLKS(TIMEOUT_CLKS), .MAX_DATA_WORDS(MAX_FRAME_WORDS)) parser (
        .clk(clk), .rstN(rstN), .bytes(rxBytes), .frame(frame));
    assign frameError = frame.endBad;

    // ---------------------------------------------------------------- program loading
    WritePortIf #(.ADDR_W(5), .DATA_W(8))  cfgWr ();
    WritePortIf #(.ADDR_W(5), .DATA_W(16)) progWr ();
    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frame(frame), .cfg(cfgWr), .ram(progWr),
        .run(run), .loadOk(frameOk));

    PioProgramCfgIf progCfg ();

    PioClockCfgIf clkCfg ();

    PioPinCfgIf pinCfg ();

    PioShiftCfgIf shiftCfg ();
    PioConfigRegs regs (.clk(clk), .rstN(rstN), .cfgWr(cfgWr),
    .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
    assign padOeInvert = pinCfg.padOeInvert;

    // ---------------------------------------------------------------- engine and its data path
    TxPortIf txPort ();
    RxPortIf rxPort ();
    logic       dataDone;
    logic [2:0] dataStatus;
    DataPush #(.DEPTH(FIFO_DEPTH), .MAX_WORDS(MAX_FRAME_WORDS)) push (
        .clk(clk), .rstN(rstN), .frame(frame), .run(run), .tx(txPort),
        .done(dataDone), .status(dataStatus));

    PioBlock #(.FIFO_DEPTH(FIFO_DEPTH)) block (
        .clk(clk), .rstN(rstN), .enable(run), .prog(progWr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins),
        .tx(txPort), .rx(rxPort), .irqFlags(), .irqClear(0));

    // ---------------------------------------------------------------- transmit
    // one acknowledgement per host frame: a rejected frame, a loaded program, or a data frame result
    logic       ackValid;
    logic [2:0] ackStatus;
    assign ackValid  = frame.endBad || frameOk || dataDone;
    assign ackStatus = frame.endBad ? frame.status : (dataDone ? dataStatus : 0);

    ByteStreamIf txBytes ();
    HostResponder #(.MAX_WORDS(MAX_FRAME_WORDS)) responder (
        .clk(clk), .rstN(rstN), .ackValid(ackValid), .ackStatus(ackStatus),
        .rx(rxPort), .out(txBytes));

    HostUartTx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) uartOut (
        .clk(clk), .rstN(rstN), .bytes(txBytes), .tx(uartTx));
endmodule
