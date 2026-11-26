// Tang Primer 20K Dock top level for the UART echo demo: UartEcho with the
// board pins only (see UartEcho.v for how it works).
`default_nettype none

module FpgaTop (
    input  logic       clk,      // 27 MHz
    input  logic       keyRstN,  // key2, idle high, low = restart both engines
    input  logic       uartRx,   // from BL702 USB-UART bridge
    output logic       uartTx,   // to BL702 USB-UART bridge
    input  logic       pmodRx,   // PMOD J5 pin 5 (L9), 3.3 V, pull-up
    output logic       pmodTx,   // PMOD J5 pin 6 (N8), 3.3 V
    output logic [3:0] ledN      // led2..led5, active low
);
    UartEcho core (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx),
        .pmodRx(pmodRx), .pmodTx(pmodTx), .ledN(ledN), .rxData(), .rxValid()
    );
endmodule
