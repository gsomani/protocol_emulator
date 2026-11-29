// FpgaTop (the UART echo of the PIO engines) with plain ports: the top level of FpgaTopTb.cpp.
// keyRstN is tied high, the power-on reset does the rest.
`default_nettype none

module FpgaTopDut (
    input  logic       clk,
    input  logic       uartRx,
    input  logic       pmodRx,
    output logic       uartTx,
    output logic       pmodTx,
    output logic [3:0] ledN
);
    FpgaTop dut (.clk(clk), .keyRstN(1'b1), .uartRx(uartRx), .uartTx(uartTx),
                 .pmodRx(pmodRx), .pmodTx(pmodTx), .ledN(ledN));
endmodule
