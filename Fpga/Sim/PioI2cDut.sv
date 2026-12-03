// PioLoadCore with PioPads (inverted output enables) on an open-drain I2C bus shared by two
// I2cSlaveModels (0x50 plain, 0x51 stretching the clock), and a HostUartRx monitor on uartTx,
// plain ports: the top level of the C++ testbench PioI2cTb.cpp. bus[0] is SDA, bus[1] is SCL.
// The slave's registers, counters and timing minima the testbench checks come out as ports.
`timescale 1ns/1ps
`default_nettype none

module PioI2cDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       uartRx,
    output logic       uartTx,
    output logic       run,
    output logic [1:0] padOeInvertOut,
    output logic [1:0] busValue,
    output logic       respValid,
    output logic [7:0] respData,
    output logic       respErr,
    output logic       uartFrameError,
    output logic [7:0] aReg16,
    output logic [7:0] aReg17,
    output logic [7:0] aReg18,
    output logic [7:0] bReg32,
    output logic [31:0] aStartCount,
    output logic [31:0] aStopCount,
    output logic [31:0] aRepStartCount,
    output logic [31:0] aNakCount,
    output logic       aStartHoldOk,
    output logic       aStopSetupOk,
    output logic       bStartHoldOk,
    output logic       bStopSetupOk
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

    I2cSlaveModel #(.ADDR(7'h50), .STRETCH_NS(0))    slaveA (.sda(bus[0]), .scl(bus[1]));
    I2cSlaveModel #(.ADDR(7'h51), .STRETCH_NS(4000)) slaveB (.sda(bus[0]), .scl(bus[1]));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));

    assign padOeInvertOut = padOeInvert[1:0];
    assign busValue       = bus;
    assign aReg16         = slaveA.mem[16];
    assign aReg17         = slaveA.mem[17];
    assign aReg18         = slaveA.mem[18];
    assign bReg32         = slaveB.mem[32];
    assign aStartCount    = 32'(slaveA.startCount);
    assign aStopCount     = 32'(slaveA.stopCount);
    assign aRepStartCount = 32'(slaveA.repStartCount);
    assign aNakCount      = 32'(slaveA.nakCount);
    assign aStartHoldOk   = slaveA.minStartHold >= 500.0;
    assign aStopSetupOk   = slaveA.minStopSetup >= 500.0;
    assign bStartHoldOk   = slaveB.minStartHold >= 500.0;
    assign bStopSetupOk   = slaveB.minStopSetup >= 500.0;
endmodule
