// PioLoadCore with the UsbHost program's pins (D+ pad 1, D- pad 2) on a USB low-speed bus that is resolved here, not with
// PioPads: the bus needs the host's 15 kohm pull-downs and the device's 1.5 kohm pull-up on D-, which is a level
// (D+ low, D- high: the idle J) when nobody drives, and a plain tri1 net cannot say that. A device model (the testbench's
// C++ usbmodel::Wire) supplies what the device drives; if the host and the device drive at once, `contention` goes high.
// The top level of the C++ testbench PioUsbTb.cpp.
`timescale 1ns/1ps
`default_nettype none

module PioUsbDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       uartRx,
    // the device on the bus
    input  logic       devOe,
    input  logic       devDp,
    input  logic       devDm,
    output logic       dpLine,
    output logic       dmLine,
    output logic       contention,
    output logic       hostDriving,
    output logic       uartTx,
    output logic       run,
    output logic       respValid,
    output logic [7:0] respData,
    output logic       respErr,
    output logic       uartFrameError
);
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    PioLoadCore #(.PROG_SRAM(PROG_SRAM)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));

    // the host drives a pin while the engine runs and its direction bit is set (the program releases the pins between packets)
    logic hostDpOe, hostDmOe;
    assign hostDpOe    = run & pins.pinsDir[1];
    assign hostDmOe    = run & pins.pinsDir[2];
    assign hostDriving = hostDpOe | hostDmOe;

    assign dpLine = hostDpOe ? pins.pinsOut[1] : (devOe ? devDp : 1'b0);      // the host's pull-down when nobody drives
    assign dmLine = hostDmOe ? pins.pinsOut[2] : (devOe ? devDm : 1'b1);      // the device's pull-up on D-
    assign contention = hostDriving & devOe;

    assign pins.pinsIn = {29'(0), dmLine, dpLine, 1'b0};
endmodule
