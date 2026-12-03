// PioLoadCore with PioPads (inverted output enables) on an open-drain PS/2 bus shared with a
// Ps2DeviceModel keyboard, and a HostUartRx monitor on uartTx, plain ports: the top level of the
// C++ testbench PioPs2Tb.cpp. bus[0] is CLK, bus[1] is DATA. What the keyboard model received
// and measured comes out as ports.
`timescale 1ns/1ps
`default_nettype none

module PioPs2Dut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    output logic        uartTx,
    output logic        run,
    output logic [1:0]  padOeInvertOut,
    output logic [1:0]  busValue,
    output logic        respValid,
    output logic [7:0]  respData,
    output logic        respErr,
    output logic        uartFrameError,
    output logic [7:0]  kbRx0,
    output logic [7:0]  kbRx1,
    output logic [7:0]  kbRx2,
    output logic [7:0]  kbRx6,
    output logic [31:0] kbRxCount,
    output logic [31:0] kbParityErrCount,
    output logic [31:0] kbInhibitCount,
    output logic        kbInhibitOk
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

    Ps2DeviceModel keyboard (.clk(bus[0]), .data(bus[1]));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));

    assign padOeInvertOut   = padOeInvert[1:0];
    assign busValue         = bus;
    assign kbRx0            = keyboard.rxBytes[0];
    assign kbRx1            = keyboard.rxBytes[1];
    assign kbRx2            = keyboard.rxBytes[2];
    assign kbRx6            = keyboard.rxBytes[6];
    assign kbRxCount        = 32'(keyboard.rxCount);
    assign kbParityErrCount = 32'(keyboard.parityErrCount);
    assign kbInhibitCount   = 32'(keyboard.inhibitCount);
    assign kbInhibitOk      = keyboard.minInhibitNs >= 100000.0;
endmodule
