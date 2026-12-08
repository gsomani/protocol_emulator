// PioLoadCore with PioPads (inverted output enables) on an open-drain I2C bus, plain ports: the top level of the C++
// testbench PioI2cTb.cpp, which decodes uartTx and has two I2C slaves (I2cSlaveModel.h) on the bus. bus[0] is SDA,
// bus[1] is SCL; devLow pulls a line low for the slaves (bit 0 SDA, bit 1 SCL), the tri1 net is the pull-up.
`timescale 1ns/1ps
`default_nettype none

module PioI2cDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       uartRx,
    input  logic [1:0] devLow,
    output logic       uartTx,
    output logic       run,
    output logic [1:0] padOeInvertOut,
    output logic [1:0] busValue,
    output logic       uartFrameError
);
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    tri1 [1:0] bus;                       // bus[0] = SDA, bus[1] = SCL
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
