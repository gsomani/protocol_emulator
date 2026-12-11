// The board top level PioLoadTop for PioLoadTopEthernetTb.cpp: the 10BASE-T transmit pair is brought out and looped back
// into the receive pair (TD+ to RD+, TD- to RD-, as Formal/EthernetLoop.sby does), and so are, for the bench's timing
// check, the 120 MHz clock of the PHY (EthernetPLL's simulation clock, built with SIM_CLOCK_120) and the MII transmit
// signals between the engines and the PHY.
`default_nettype none

module PioLoadTopEthernetDut (
    input  logic       clk,
    input  logic       keyRstN,
    input  logic       uartRx,
    output logic       uartTx,
    output logic [3:0] ledN,
    output logic       plusTD,
    output logic       minusTD,
    output logic       clock120,            // the PHY's clock
    output logic       clockTX,             // MII TX_CLK, from the PHY (120 MHz domain)
    output logic       enableTX,            // MII TX_EN and TXD, from the top level's flops (27 MHz domain)
    output logic [3:0] dataTX,
    output logic       uartFrameError
);
    tri1 [4:0] pad;

    PioLoadTop #(.LED_STRETCH_BITS(12)) dut (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx), .pad(pad), .ledN(ledN),
        .plusTD(plusTD), .minusTD(minusTD), .plusRD(plusTD), .minusRD(minusTD), .probeRX());

    assign clock120 = dut.clk120;
    assign clockTX  = dut.clockTX;
    assign enableTX = dut.enableTX;
    assign dataTX   = dut.dataTX;

    assign uartFrameError = 1'b0;           // the LED shows it
endmodule
