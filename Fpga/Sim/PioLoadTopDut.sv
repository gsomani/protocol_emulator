// The board top level PioLoadTop with a MOSI -> MISO jumper (pad 2 tied to pad 0), plain ports:
// the top level of PioLoadTopTb.cpp, which decodes uartTx.
// The pads are a tri1 bus (weak pull-up, like PULL_MODE=UP); pad3 is brought out to check it.
`default_nettype none

module PioLoadTopDut (
    input  logic       clk,
    input  logic       keyRstN,
    input  logic       uartRx,
    output logic       uartTx,
    output logic [3:0] ledN,
    output logic       pad3,
    output logic       uartFrameError
);
    tri1 [4:0] pad;
    assign pad[2] = pad[0];                 // jumper: MOSI to MISO
    assign pad3   = pad[3];

    PioLoadTop #(.LED_STRETCH_BITS(12)) dut (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx), .pad(pad), .ledN(ledN), .plusTD(), .minusTD(), .plusRD(1'b0), .minusRD(1'b1), .probeRX());

    assign uartFrameError = 1'b0;           // the LED shows it; the testbench checks ledN[2]
endmodule
