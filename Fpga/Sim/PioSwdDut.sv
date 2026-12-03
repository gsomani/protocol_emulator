// PioLoadCore with PioPads (push-pull, bus pulled up) on SWCLK (pad 0) and SWDIO (pad 1), a
// SwdTargetModel as the debug port, a logic analyzer like the Pico's SwdCapture firmware
// (SWDIO about 90 ns after every falling SWCLK edge) and a HostUartRx monitor on uartTx, plain
// ports: the top level of the C++ testbench PioSwdTb.cpp. bus[0] is SWCLK, bus[1] is SWDIO.
// The testbench reads the captured samples 32 at a time: set captureIdx, read captureWord.
`timescale 1ns/1ps
`default_nettype none

module PioSwdDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    input  logic [11:0] captureIdx,
    output logic        uartTx,
    output logic        run,
    output logic [1:0]  padOeInvertOut,
    output logic [1:0]  busValue,
    output logic        respValid,
    output logic [7:0]  respData,
    output logic        respErr,
    output logic        uartFrameError,
    output logic [31:0] captureCount,
    output logic [31:0] captureWord,
    output logic [31:0] resetCount,
    output logic [31:0] badRequestCount,
    output logic [31:0] tselCount,
    output logic        selected,
    output logic [31:0] requestCount,
    output logic [31:0] waitCount,
    output logic [31:0] okCount,
    output logic [31:0] dataParityErrors,
    output logic [31:0] ctrlStat,
    output logic [31:0] select,
    output logic [31:0] lastWriteData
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

    SwdTargetModel #(.WAIT_FIRST(1)) target (.swclk(bus[0]), .swdio(bus[1]));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));

    // the logic analyzer
    logic samples [0:65535];
    integer sampleCount = 0;
    always @(negedge bus[0]) begin
        #90;
        samples[sampleCount % 65536] = bus[1];
        sampleCount = sampleCount + 1;
    end
    assign captureCount = 32'(sampleCount);
    always_comb begin
        captureWord = 0;
        for (int sb = 0; sb < 32; sb++)
            captureWord[31 - sb] = (32 * int'(captureIdx) + sb < sampleCount) ? samples[(32 * int'(captureIdx) + sb) % 65536] : 1'b0;
    end

    assign padOeInvertOut   = padOeInvert[1:0];
    assign busValue         = bus;
    assign resetCount       = 32'(target.resetCount);
    assign badRequestCount  = 32'(target.badRequestCount);
    assign tselCount        = 32'(target.tselCount);
    assign selected         = target.selected;
    assign requestCount     = 32'(target.requestCount);
    assign waitCount        = 32'(target.waitCount);
    assign okCount          = 32'(target.okCount);
    assign dataParityErrors = 32'(target.dataParityErrors);
    assign ctrlStat         = target.ctrlStat;
    assign select           = target.select;
    assign lastWriteData    = target.lastWriteData;
endmodule
