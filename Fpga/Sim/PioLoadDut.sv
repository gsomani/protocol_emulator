// PioLoadCore with plain ports: the top level of the C++ testbench PioLoadTb.cpp, which drives uartRx and rstN,
// decodes uartTx and has the two SPI slaves (SpiSlaveModel.h) on the pads MOSI 0, SCK 1, MISO 2 (the loaded SPI
// program decides who drives them).
`default_nettype none

module PioLoadDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    input  logic        miso,              // from the slave that is selected
    output logic        uartTx,
    output logic        run,
    output logic        sck,
    output logic        mosi,
    output logic        uartFrameError
);
    logic        frameOk, frameError, byteValid;
    PioPinsIf    pins ();

    assign mosi = pins.pinsDir[0] & pins.pinsOut[0];
    assign sck  = pins.pinsDir[1] & pins.pinsOut[1];

    assign pins.pinsIn = {29'(0), miso, sck, mosi};
    PioLoadCore #(.FIFO_DEPTH(8), .MAX_FRAME_WORDS(8), .PROG_SRAM(PROG_SRAM)) core (            // the old sizes: this testbench checks the "TX FIFO full" status at 8 words
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));
endmodule
