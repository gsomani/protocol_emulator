// PioLoadCore with two SPI slave models and a HostUartRx monitor on uartTx, plain ports:
// the top level of the C++ testbench PioLoadTb.cpp. The testbench drives uartRx, csN and rstN;
// the pads are MOSI 0, SCK 1, MISO 2 (the loaded SPI program decides who drives them).
`default_nettype none

module PioLoadDut #(
    parameter bit PROG_SRAM = 1'b0       // program memories in SRAM macros (the *SramTb builds set it)
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        uartRx,
    input  logic [1:0]  csN,               // chip select per slave, driven by the testbench
    output logic        uartTx,
    output logic        run,
    output logic        sck,
    output logic [31:0] slaveRx0,
    output logic [31:0] slaveRx1,
    output logic        respValid,
    output logic [7:0]  respData,
    output logic        respErr,
    output logic        uartFrameError
);
    logic        frameOk, frameError, byteValid;
    logic        mosi, miso;
    logic [1:0]  misoW;
    PioPinsIf    pins ();

    assign mosi = pins.pinsDir[0] & pins.pinsOut[0];
    assign sck  = pins.pinsDir[1] & pins.pinsOut[1];
    assign miso = csN[0] ? misoW[1] : misoW[0];

    assign pins.pinsIn = {29'(0), miso, sck, mosi};
    PioLoadCore #(.FIFO_DEPTH(8), .MAX_FRAME_WORDS(8), .PROG_SRAM(PROG_SRAM)) core (            // the old sizes: this testbench checks the "TX FIFO full" status at 8 words
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    logic [31:0] slaveTx = 32'h5AC30F81;
    SpiSlaveModel #(.CPHA(0)) slave0 (.csN(csN[0]), .sck(sck), .mosi(mosi), .miso(misoW[0]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx0));
    SpiSlaveModel #(.CPHA(1)) slave1 (.csN(csN[1]), .sck(sck), .mosi(mosi), .miso(misoW[1]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx1));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));
endmodule
