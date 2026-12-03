// PioLoadCore with PioPads (push-pull) on TCK (pad 0), TDI (pad 1), TMS (pad 2) and TDO (pad 3), a
// JtagTapModel as the device under test and a HostUartRx monitor on uartTx, plain ports: the top
// level of the C++ testbench PioJtagTb.cpp. bus[0] is TCK, bus[1] TDI, bus[2] TMS, bus[3] TDO.
`timescale 1ns/1ps
`default_nettype none

module PioJtagDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    output logic        uartTx,
    output logic        run,
    output logic [3:0]  padOeInvertOut,
    output logic [3:0]  busValue,
    output logic        respValid,
    output logic [7:0]  respData,
    output logic        respErr,
    output logic        uartFrameError,
    output logic [31:0] resetCount,
    output logic [31:0] irScans,
    output logic [31:0] drScans,
    output logic [31:0] irBits,
    output logic [31:0] drBits,
    output logic [3:0]  lastIr,
    output logic [31:0] user,
    output logic [31:0] lastUserWrite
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

    JtagTapModel tap (.tck(bus[0]), .tdi(bus[1]), .tms(bus[2]), .tdo(bus[3]));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));

    assign padOeInvertOut = padOeInvert[3:0];
    assign busValue       = bus;
    assign resetCount     = 32'(tap.resetCount);
    assign irScans        = 32'(tap.irScans);
    assign drScans        = 32'(tap.drScans);
    assign irBits         = 32'(tap.irBits);
    assign drBits         = 32'(tap.drBits);
    assign lastIr         = tap.lastIr;
    assign user           = tap.user;
    assign lastUserWrite  = tap.lastUserWrite;
endmodule
