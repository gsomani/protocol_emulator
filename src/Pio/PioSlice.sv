// One engine of the loader with everything that is its own: the program loader, the configuration registers,
// the data push into its TX FIFO and the PIO block. The frames come from the shared FrameParser; this slice acts
// only on the ones addressed to it (frame.engine == ENGINE), so two slices on one serial link are two
// independent engines, each with its own program, settings and FIFOs.
//
// The frame events (start, payload byte, end) are gated here; the rest of the frame (type, length, index, byte, status)
// is passed on as it is, which is all ProgramLoader and DataPush need. A frame that fails (bad checksum, length or
// time-out) is reported to the engine its type byte named and stops only that engine.
//
// The IRQ flags are shared with the other slice, as those of the state machines of a PIO block are: every slice keeps a copy, tells the other
// what it sets and clears (irqSet, irqClr) and applies what it is told (irqExtSet, irqExtClr), see PioEngine.
`default_nettype none

module PioSlice #(
    parameter int ENGINE          = 0,
    parameter int FIFO_DEPTH      = 512,
    parameter bit PROG_SRAM       = 1'b0,
    parameter bit FIFO_SRAM       = 1'b0,
    parameter int RX_FIFO_DEPTH   = FIFO_DEPTH,
    parameter bit RX_FIFO_SRAM    = FIFO_SRAM
) (
    input  logic        clk,
    input  logic        rstN,
    FrameIf.sink        hostFrame,           // from FrameParser
    PioPinsIf.engine    pins,                // this engine's view of the pads
    RxPortIf.fifo       rx,                  // read by the host responder
    output logic [7:0]  padOeInvert,
    output logic        run,
    output logic        frameOk,             // pulse: program loaded and started
    output logic        ackValid,            // pulse: this engine's frame is done, acknowledge it
    output logic [2:0]  ackStatus,
    input  logic [7:0]  irqExtSet,           // IRQ flags the other slice sets and clears this cycle
    input  logic [7:0]  irqExtClr,
    output logic [7:0]  irqSet,              // and what this slice sets and clears
    output logic [7:0]  irqClr
);
    import HostProtocolPkg::*;

    logic mine;
    assign mine = (hostFrame.engine == 1'(ENGINE));

    FrameIf frame ();
    assign frame.frameStart   = hostFrame.frameStart   && mine;
    assign frame.frameType    = hostFrame.frameType;
    assign frame.engine       = hostFrame.engine;
    assign frame.frameLen     = hostFrame.frameLen;
    assign frame.payloadValid = hostFrame.payloadValid && mine;
    assign frame.payloadIdx   = hostFrame.payloadIdx;
    assign frame.payloadByte  = hostFrame.payloadByte;
    assign frame.endOk        = hostFrame.endOk        && mine;
    assign frame.endBad       = hostFrame.endBad       && mine;
    assign frame.status       = hostFrame.status;

    WritePortIf #(.ADDR_W(6), .DATA_W(8))  cfgWr ();
    WritePortIf #(.ADDR_W(PioIsaPkg::PROG_ADDR_BITS), .DATA_W(16)) progWr ();
    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frame(frame), .cfg(cfgWr), .ram(progWr),
        .run(run), .loadOk(frameOk));

    PioProgramCfgIf progCfg ();
    PioClockCfgIf   clkCfg ();
    PioPinCfgIf     pinCfg ();
    PioShiftCfgIf   shiftCfg ();
    PioConfigRegs regs (.clk(clk), .rstN(rstN), .cfgWr(cfgWr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
    assign padOeInvert = pinCfg.padOeInvert;

    TxPortIf txPort ();
    logic       dataDone;
    logic [2:0] dataStatus;
    DataPush push (
        .clk(clk), .rstN(rstN), .frame(frame), .run(run), .tx(txPort),
        .done(dataDone), .status(dataStatus));

    PioBlock #(.SM_ID(ENGINE), .FIFO_DEPTH(FIFO_DEPTH), .PROG_SRAM(PROG_SRAM), .TX_STAGED(1'b1), .FIFO_SRAM(FIFO_SRAM),
               .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .RX_FIFO_SRAM(RX_FIFO_SRAM)) block (
        .clk(clk), .rstN(rstN), .enable(run), .prog(progWr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins),
        .tx(txPort), .rx(rx), .irqFlags(), .irqClear(8'h00),
        .irqExtSet(irqExtSet), .irqExtClr(irqExtClr), .irqSet(irqSet), .irqClr(irqClr));

    // a frame that sets IRQ flags (PioLoadCore sets them) is acknowledged by the engine it names, with status 0
    assign ackValid  = frame.endBad || frameOk || dataDone || (frame.endOk && frame.frameType == TYPE_IRQ);
    assign ackStatus = frame.endBad ? frame.status : (dataDone ? dataStatus : 3'd0);
endmodule
