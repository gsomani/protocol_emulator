// Generic PIO block: a PioEngine with a writable program memory. No protocol is
// built in; load any program through the `prog` port while `enable` is low,
// set the program-dependent settings (wrap, side-set) and the pin/shift/clock
// configuration (all in the PioConfigIf), then raise `enable`. The settings the
// assembler reports for a program (wrap target/source, side-set bits/optional/
// pindirs) come from that interface instead of a generated ROM.
//
// One state machine for now; more can be added behind the same interfaces later.
`default_nettype none

module PioBlock #(
    parameter SM_ID      = 0,
    parameter FIFO_DEPTH = 4,
    parameter bit PROG_SRAM = 1'b0,       // program memory in an SRAM macro (ASIC) instead of flops
    parameter bit TX_STAGED = 1'b0,       // the TX FIFO's words wait for tx.commit (PioFifo)
    parameter bit FIFO_SRAM = 1'b0,       // the TX FIFO in an SRAM macro (ASIC, FIFO_DEPTH 64)
    parameter RX_FIFO_DEPTH = FIFO_DEPTH, // the RX FIFO (see PioEngine)
    parameter bit RX_FIFO_SRAM = FIFO_SRAM
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        enable,           // low: held in reset state, program may be (re)loaded

    WritePortIf.target  prog,             // program memory write port
    // settings
    PioProgramCfgIf.user progCfg,         // wrap, side-set
    PioClockCfgIf.user   clkCfg,          // clock divider
    PioPinCfgIf.user     pinCfg,          // pin mapping, initial pin values
    PioShiftCfgIf.user   shiftCfg,        // shift control, STATUS source

    PioPinsIf.engine     pins,            // pads
    TxPortIf.fifo        tx,              // CPU side of the TX FIFO
    RxPortIf.fifo        rx,              // CPU side of the RX FIFO

    // IRQ flags
    output logic [7:0]  irqFlags,
    input  logic [7:0]  irqClear,
    input  logic [7:0]  irqExtSet,       // see PioEngine: sharing the flags with another engine
    input  logic [7:0]  irqExtClr,
    output logic [7:0]  irqSet,
    output logic [7:0]  irqClr
);
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] instrAddr;
    logic [15:0] instr;

    if (PROG_SRAM) begin : g
        PioProgramSram programRam (.clk(clk), .wr(prog), .rdAddr(instrAddr), .rdData(instr));
    end else begin : g
        PioProgramRam programRam (.clk(clk), .wr(prog), .rdAddr(instrAddr), .rdData(instr));
    end

    PioEngine #(.SM_ID(SM_ID), .FIFO_DEPTH(FIFO_DEPTH), .PROG_SRAM(PROG_SRAM), .TX_STAGED(TX_STAGED), .FIFO_SRAM(FIFO_SRAM),
               .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .RX_FIFO_SRAM(RX_FIFO_SRAM)) engine (
        .clk(clk), .rstN(rstN), .enable(enable), .instrAddr(instrAddr), .instr(instr),

        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx), .irqFlags(irqFlags), .irqClear(irqClear),
        .irqExtSet(irqExtSet), .irqExtClr(irqExtClr), .irqSet(irqSet), .irqClr(irqClr)
    );
endmodule
