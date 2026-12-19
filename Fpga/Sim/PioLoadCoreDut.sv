// PioLoadCore with PioPads on N_PADS pads, plain ports: the top level of the C++ testbenches that talk to the loader
// over the serial line and run a protocol on the pads (PioLoadTb, PioI2cTb, PioPs2Tb, PioSwdTb, PioJtagTb, PioUartTb,
// the USB testbenches), and the master side of PioPicoTargetDut.
//  * The testbench drives uartRx and decodes uartTx (HostLink.h).
//  * bus[n] is pad n. Each pad has a pull resistor, up unless its bit of PULL_DOWN is set (a released pad of the SPI
//    master reads 0, USB's D+ has the host's pull-down and D- the device's pull-up), and two drivers: the FPGA's pad
//    cell (PioPads) and the device of the testbench, which drives pad n with devOut[n] while devOe[n] is set (an
//    open-drain device keeps devOut at 0 and pulls with devOe). The device models are C++ (Fpga/Sim/*Model.h).
//  * busValue is the level of every pad, hostOe the pads the FPGA drives now.
`timescale 1ns/1ps
`default_nettype none

module PioLoadCoreDut #(
    parameter bit PROG_SRAM       = 1'b0,          // program memories in SRAM macros (the *SramTb builds set it)
    parameter int CLK_HZ          = 30_000_000,    // the core clock (the Makefile sets the chip's, chipTbVars)
    parameter int BAUD            = 115_200,       // the host link (the Makefile sets the chip's)
    parameter int FIFO_DEPTH      = 512,           // PioLoadCore's sizes (the Makefile sets the chip's)
    parameter int MAX_FRAME_WORDS = 64,
    parameter bit FIFO_SRAM       = 1'b0,          // the TX FIFOs in dual-port SRAM macros (the *SramTb builds set it; FIFO_DEPTH 64)
    parameter int RX_FIFO_DEPTH   = FIFO_DEPTH,    // the RX FIFOs (the Makefile sets the chip's)
    parameter bit RX_FIFO_SRAM    = FIFO_SRAM,
    parameter int N_PADS          = 2,             // at most 8 (the pad settings of the load frame have 8 bits)
    parameter logic [N_PADS-1:0] PULL_DOWN = '0    // pads pulled down instead of up
) (
    input  logic              clk,
    input  logic              rstN,
    input  logic              uartRx,
    input  logic [N_PADS-1:0] devOe,
    input  logic [N_PADS-1:0] devOut,
    output logic              uartTx,
    output logic              run,
    output logic              uartFrameError,
    output logic [N_PADS-1:0] busValue,
    output logic [N_PADS-1:0] hostOe,
    output logic [N_PADS-1:0] padOeInvertOut
);
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    wire [N_PADS-1:0] bus;
    PioPads #(.N_PADS(N_PADS)) pads (
        .pad(bus), .enable(run), .oeInvert(padOeInvert[N_PADS-1:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

    PioLoadCore #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .FIFO_DEPTH(FIFO_DEPTH), .MAX_FRAME_WORDS(MAX_FRAME_WORDS), .PROG_SRAM(PROG_SRAM),
                  .FIFO_SRAM(FIFO_SRAM), .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .RX_FIFO_SRAM(RX_FIFO_SRAM)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    // a pull-up is a pullup on the net; a pull-down is a driver of 0 while neither the pad cell nor the device drives
    // (Verilator has no pull-ups and pull-downs on one net)
    genvar i;
    generate
        for (i = 0; i < N_PADS; i = i + 1) begin : pad
            if (PULL_DOWN[i]) begin : down
                assign bus[i] = devOe[i] ? devOut[i] : (hostOe[i] ? 1'bz : 1'b0);
            end else begin : up
                pullup (bus[i]);
                assign bus[i] = devOe[i] ? devOut[i] : 1'bz;
            end
        end
    endgenerate

    assign busValue       = bus;
    assign hostOe         = run ? (pins.pinsDir[N_PADS-1:0] ^ padOeInvert[N_PADS-1:0]) : '0;     // as PioPads decides
    assign padOeInvertOut = padOeInvert[N_PADS-1:0];
endmodule
