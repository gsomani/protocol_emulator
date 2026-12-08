// PioLoadCore with PioPads (push-pull) on TCK (pad 0), TDI (pad 1), TMS (pad 2) and TDO (pad 3), plain ports: the top
// level of the C++ testbench PioJtagTb.cpp, which decodes uartTx and has the TAP (JtagTapModel.h) on the bus.
// bus[0] is TCK, bus[1] TDI, bus[2] TMS, bus[3] TDO; the TAP drives TDO through devOe and devOut.
`timescale 1ns/1ps
`default_nettype none

module PioJtagDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    input  logic        devOe,
    input  logic        devOut,
    output logic        uartTx,
    output logic        run,
    output logic [3:0]  padOeInvertOut,
    output logic [3:0]  busValue,
    output logic        uartFrameError
);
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

    assign bus[3] = devOe ? devOut : 1'bz;

    assign padOeInvertOut = padOeInvert[3:0];
    assign busValue       = bus;
endmodule
