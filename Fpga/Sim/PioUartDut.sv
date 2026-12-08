// PioLoadCore with PioPads (push-pull) on the FPGA's UART pins, RX pad 0 and TX pad 1, plain ports: the top level of
// the C++ testbench PioUartTb.cpp, which decodes uartTx, has a UART peer that drives pad 0 through peerLine (8N1 at
// 115200 baud like the Pico's PIO UART, UartModel.h) and decodes pad 1. bus[0] is the FPGA's RX line, bus[1] its TX
// line. The program loaded decides what the FPGA does: UartRx.pio hands the peer's bytes to the host as RX words,
// UartTx.pio sends the bytes the host gives it.
`timescale 1ns/1ps
`default_nettype none

module PioUartDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       uartRx,
    input  logic       peerLine,          // the peer's transmitter
    output logic       uartTx,
    output logic       run,
    output logic [1:0] busValue,
    output logic       uartFrameError
);
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    tri1 [1:0] bus;                       // bus[0] = the FPGA's RX, bus[1] = its TX
    PioPads #(.N_PADS(2)) pads (
        .pad(bus), .enable(run), .oeInvert(padOeInvert[1:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

    PioLoadCore #(.PROG_SRAM(PROG_SRAM)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    assign bus[0] = peerLine ? 1'bz : 1'b0;    // pulls the line low for a 0 and releases it for a 1
                                               // (a plain driver on one bit of the tri1 net stops Verilator pulling the other bit up)
    assign busValue = bus;
endmodule
