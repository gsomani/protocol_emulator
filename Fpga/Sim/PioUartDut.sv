// PioLoadCore with PioPads (push-pull) on the FPGA's UART pins, RX pad 0 and TX pad 1, a UART peer that drives pad 0 (a
// HostUartTx, 8N1 at 115200 baud like the Pico's PIO UART) and an independent HostUartRx monitor that decodes pad 1, plus the
// usual HostUartRx monitor on uartTx: the top level of the C++ testbench PioUartTb.cpp. bus[0] is the FPGA's RX line,
// bus[1] its TX line. The program loaded decides what the FPGA does: UartRx.pio hands the peer's bytes to the host as RX words,
// UartTx.pio sends the bytes the host gives it, and the monitor decodes them.
`timescale 1ns/1ps
`default_nettype none

module PioUartDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       uartRx,
    output logic       uartTx,
    output logic       run,
    output logic [1:0] busValue,
    output logic       respValid,
    output logic [7:0] respData,
    output logic       respErr,
    output logic       uartFrameError,
    // the peer: a byte for the FPGA's receiver
    input  logic [7:0] peerData,
    input  logic       peerValid,
    output logic       peerReady,
    // what the FPGA's transmitter put on its pin
    output logic [7:0] monData,
    output logic       monValid,
    output logic       monErr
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

    HostUartRxDut hostMonitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));

    // the peer UART transmitter drives the FPGA's RX line
    ByteStreamIf peerBytes ();
    assign peerBytes.data  = peerData;
    assign peerBytes.valid = peerValid;
    assign peerReady       = peerBytes.ready;
    logic peerTx;
    HostUartTx peer (.clk(clk), .rstN(rstN), .bytes(peerBytes), .tx(peerTx));
    assign bus[0] = peerTx ? 1'bz : 1'b0;      // pulls the line low for a 0 and releases it for a 1, like the other models
                                               // (a plain driver on one bit of the tri1 net stops Verilator pulling the other bit up)

    // a monitor on the FPGA's TX line
    HostUartRxDut txMonitor (.clk(clk), .rstN(rstN), .rx(bus[1]), .data(monData), .valid(monValid), .frameError(monErr));

    assign busValue = bus;
endmodule
