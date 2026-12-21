// Two PIO engines that a laptop controls entirely over one UART:
//
//   uartRx -> HostUartRx -> FrameParser -+-> PioSlice 0: ProgramLoader, PioConfigRegs, DataPush, PioBlock
//                                        +-> PioSlice 1: the same, for the frames whose type has TYPE_ENGINE1 added
//   uartTx <- HostUartTx <- HostResponder <- acknowledgements, the RX FIFOs of both engines
//
// The engines share the pads (the pin signals below are the merged result), so a transmitter on one engine
// and a receiver on the other make a full-duplex port on the same pins. Engine 0 alone behaves as before.
// The two engines also share the eight IRQ flags, as the state machines of a PIO block do: `irq set`, `irq clear` and `wait irq` of one engine
// act on the flags the other one sees, so one can signal the other (a program that wants its own flag uses a relative index, `irq 4 rel`, which
// adds the engine number to the low two bits). Set wins over clear when both happen in the same cycle. The host sets flags too, with a
// frame of type 03 (or 13; either engine acknowledges it): a program can wait for the host's word to start something whose data is
// already in its TX FIFO, such as an Ethernet frame (the host link is far slower than most protocols).

// No protocol is built in. A load frame stops the engine, writes the program and
// settings, and starts it when the checksum is good; data frames feed its TX
// FIFO; words it pushes to its RX FIFO come back as data frames; every host
// frame is acknowledged with a status code (see FrameParser, DataPush).
// Pads and the board top level are outside: the PioPinsIf carries the 32 pad
// signals, and `padOeInvert` says which pads have an inverted output enable.
`default_nettype none

module PioLoadCore #(
    parameter int CLK_HZ       = 30_000_000,
    parameter int BAUD         = 115_200,
    parameter int TIMEOUT_CLKS = 300_000,      // 10 ms at 30 MHz: abandon a frame that stalls this long
    parameter int FIFO_DEPTH   = 512,          // engine FIFO depth, words, TX and RX (power of 2, at most 512; block RAM from 64)
    parameter int MAX_FRAME_WORDS = 64,        // words in a data frame, both ways (at most 64, and at most FIFO_DEPTH)
    parameter bit PROG_SRAM       = 1'b0,      // program memories in SRAM macros (ASIC) instead of flops
    parameter bit FIFO_SRAM       = 1'b0,      // the TX FIFOs in dual-port SRAM macros (ASIC; FIFO_DEPTH 64)
    parameter int RX_FIFO_DEPTH   = FIFO_DEPTH, // the RX FIFOs: as the TX FIFOs unless set (HostResponder sends what an RX FIFO
    parameter bit RX_FIFO_SRAM    = FIFO_SRAM   //  holds: RX_FIFO_DEPTH words a frame, FIFO_DEPTH when the engine is joined)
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

    // ---------------------------------------------------------------- IRQ flags from the host
    // the flags of a type-03 frame (the low byte of its word), set in both engines' copies in the clock its checksum is found good
    import HostProtocolPkg::*;
    logic [7:0] hostIrqMask, hostIrqSet;
    always_ff @(posedge clk)
        if (frame.payloadValid && frame.frameType == TYPE_IRQ && frame.payloadIdx == 9'd0) hostIrqMask <= frame.payloadByte;
    assign hostIrqSet = (frame.endOk && frame.frameType == TYPE_IRQ) ? hostIrqMask : 8'h00;

    // ---------------------------------------------------------------- program loading
    // two engines behind the one serial link: each acts on the frames addressed to it (type + 10h for engine 1)
    PioPinsIf pins0 (), pins1 ();
    RxPortIf  rxPort0 (), rxPort1 ();
    logic [7:0] oeInvert0, oeInvert1;
    logic       run0, run1, ok0, ok1, ackValid0, ackValid1;
    logic [2:0] ackStatus0, ackStatus1;
    logic [7:0] irqSet0, irqClr0, irqSet1, irqClr1;     // the IRQ flags are shared: each slice tells the other what it writes
    logic [7:0] irqExtSet0, irqExtSet1;                 // what each slice is told to set: the other's sets and the host's
    assign irqExtSet0 = irqSet1 | hostIrqSet;
    assign irqExtSet1 = irqSet0 | hostIrqSet;
    PioSlice #(.ENGINE(0), .FIFO_DEPTH(FIFO_DEPTH), .PROG_SRAM(PROG_SRAM), .FIFO_SRAM(FIFO_SRAM),
               .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .RX_FIFO_SRAM(RX_FIFO_SRAM)) slice0 (
        .clk(clk), .rstN(rstN), .hostFrame(frame), .pins(pins0), .rx(rxPort0), .padOeInvert(oeInvert0),
        .run(run0), .frameOk(ok0), .ackValid(ackValid0), .ackStatus(ackStatus0),
        .irqExtSet(irqExtSet0), .irqExtClr(irqClr1), .irqSet(irqSet0), .irqClr(irqClr0));
    PioSlice #(.ENGINE(1), .FIFO_DEPTH(FIFO_DEPTH), .PROG_SRAM(PROG_SRAM), .FIFO_SRAM(FIFO_SRAM),
               .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .RX_FIFO_SRAM(RX_FIFO_SRAM)) slice1 (
        .clk(clk), .rstN(rstN), .hostFrame(frame), .pins(pins1), .rx(rxPort1), .padOeInvert(oeInvert1),
        .run(run1), .frameOk(ok1), .ackValid(ackValid1), .ackStatus(ackStatus1),
        .irqExtSet(irqExtSet1), .irqExtClr(irqClr0), .irqSet(irqSet1), .irqClr(irqClr1));
    assign run        = run0 || run1;
    assign frameOk    = ok0 || ok1;

    // The engines share the pads, as the state machines of a Pico share its GPIOs: a pad belongs to engine 1 when it
    // drives it (it runs, and its direction bit, inverted by its pad setting, says drive), otherwise to engine 0: when both
    // drive the same pad engine 1 wins, as the higher state machine does on a Pico. Each engine reads the pad levels.
    logic [31:0] drive1;
    always_comb begin
        drive1 = '0;
        for (int n = 0; n < 8; n++) begin
            drive1[n] = run1 && (pins1.pinsDir[n] ^ oeInvert1[n]);
        end
        for (int n = 0; n < 32; n++) begin
            pins.pinsOut[n] = drive1[n] ? pins1.pinsOut[n] : pins0.pinsOut[n];
            pins.pinsDir[n] = drive1[n] ? pins1.pinsDir[n] : pins0.pinsDir[n];
        end
        for (int n = 0; n < 8; n++) padOeInvert[n] = drive1[n] ? oeInvert1[n] : oeInvert0[n];
    end
    assign pins0.pinsIn = pins.pinsIn;
    assign pins1.pinsIn = pins.pinsIn;

    // one acknowledgement at a time: a frame's engine is the one that reports it
    logic       ackValid, ackEngine;
    logic [2:0] ackStatus;
    assign ackValid  = ackValid0 || ackValid1;
    assign ackEngine = ackValid1 && !ackValid0;
    assign ackStatus = ackEngine ? ackStatus1 : ackStatus0;

    ByteStreamIf txBytes ();
    HostResponder #(.MAX_WORDS(MAX_FRAME_WORDS)) responder (
        .clk(clk), .rstN(rstN), .ackValid(ackValid), .ackStatus(ackStatus), .ackEngine(ackEngine),
        .rx0(rxPort0), .rx1(rxPort1), .out(txBytes));

    HostUartTx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) uartOut (
        .clk(clk), .rstN(rstN), .bytes(txBytes), .tx(uartTx));
endmodule
