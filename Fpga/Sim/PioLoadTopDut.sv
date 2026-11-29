// The board top level PioLoadTop with a MOSI -> MISO jumper (pad 2 tied to pad 0) and a
// HostUartRx monitor on uartTx, plain ports: the top level of PioLoadTopTb.cpp.
// The pads are a tri1 bus (weak pull-up, like PULL_MODE=UP); pad3 is brought out to check it.
`default_nettype none

module PioLoadTopDut (
    input  logic       clk,
    input  logic       keyRstN,
    input  logic       uartRx,
    output logic       uartTx,
    output logic [3:0] ledN,
    output logic       pad3,
    output logic       respValid,
    output logic [7:0] respData,
    output logic       respErr,
    output logic       uartFrameError
);
    tri1 [4:0] pad;
    assign pad[2] = pad[0];                 // jumper: MOSI to MISO
    assign pad3   = pad[3];

    PioLoadTop #(.LED_STRETCH_BITS(12)) dut (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx), .pad(pad), .ledN(ledN));

    assign uartFrameError = 1'b0;           // the LED shows it; the testbench checks ledN[2]
    HostUartRxDut monitor (.clk(clk), .rstN(keyRstN), .rx(uartTx), .data(respData), .valid(respValid), .frameError(respErr));
endmodule
