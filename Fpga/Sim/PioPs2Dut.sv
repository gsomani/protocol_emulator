// PioLoadCore with PioPads (inverted output enables) on an open-drain PS/2 bus, plain ports: the top level of the C++
// testbench PioPs2Tb.cpp, which decodes uartTx and has a keyboard (Ps2DeviceModel.h) on the bus. bus[0] is CLK, bus[1]
// is DATA; devLow pulls a line low for the keyboard (bit 0 CLK, bit 1 DATA), the tri1 net is the pull-up.
`timescale 1ns/1ps
`default_nettype none

module PioPs2Dut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    input  logic [1:0]  devLow,
    output logic        uartTx,
    output logic        run,
    output logic [1:0]  padOeInvertOut,
    output logic [1:0]  busValue,
    output logic        uartFrameError
);
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    tri1 [1:0] bus;                       // bus[0] = CLK, bus[1] = DATA
    PioPads #(.N_PADS(2)) pads (
        .pad(bus), .enable(run), .oeInvert(padOeInvert[1:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

    PioLoadCore #(.PROG_SRAM(PROG_SRAM)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    assign bus[0] = devLow[0] ? 1'b0 : 1'bz;
    assign bus[1] = devLow[1] ? 1'b0 : 1'bz;

    assign padOeInvertOut = padOeInvert[1:0];
    assign busValue       = bus;
endmodule
