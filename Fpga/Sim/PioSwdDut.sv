// PioLoadCore with PioPads (push-pull, bus pulled up) on SWCLK (pad 0) and SWDIO (pad 1), plain ports: the top level
// of the C++ testbench PioSwdTb.cpp, which decodes uartTx and has the debug port (SwdTargetModel.h) and a logic
// analyzer on the bus. bus[0] is SWCLK, bus[1] is SWDIO; the target drives SWDIO through devOe and devOut.
`timescale 1ns/1ps
`default_nettype none

module PioSwdDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    input  logic        devOe,
    input  logic        devOut,
    output logic        uartTx,
    output logic        run,
    output logic [1:0]  padOeInvertOut,
    output logic [1:0]  busValue,
    output logic        uartFrameError
);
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

    assign bus[1] = devOe ? devOut : 1'bz;

    assign padOeInvertOut = padOeInvert[1:0];
    assign busValue       = bus;
endmodule
