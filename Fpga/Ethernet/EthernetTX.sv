// The transmit half of the 10BASE-T PHY: MII nibbles from the MAC in, the TD+/TD- pads out, at 120 MHz.
// ManchesterTX times the bits and the start of idle, NLPGen sends link pulses while no frame is on the line, and
// TXDriver puts either on the two pads.
`default_nettype none

module EthernetTX #(
    parameter int NLP_PERIOD_CLOCKS    = 1_920_000,   // 16 ms at 120 MHz
    parameter int NLP_PULSE_CLOCKS     = 12,          // 100 ns
    parameter int CLOCKS_PER_HALF_BIT  = 6,           // 120 MHz / 20 MHz
    parameter int START_OF_IDLE_CLOCKS = 36           // 300 ns
) (
    input  logic       clk,                       // 120 MHz
    input  logic       rstN,                      // synchronous to clk
    input  logic       enableTX,                  // MII TX_EN, from the MAC's clock domain
    input  logic [3:0] dataTX,                    // MII TXD, from the MAC's clock domain
    output logic       clockTX,                   // MII TX_CLK, 2.5 MHz
    output logic       busy,                      // a frame is on the line (activity LED)
    output logic       plusTD,                    // to TD+ through a series resistor
    output logic       minusTD                    // to TD- through a series resistor
);
    logic driveLine, levelLine, pulseNLP;

    ManchesterTX #(.CLOCKS_PER_HALF_BIT(CLOCKS_PER_HALF_BIT), .START_OF_IDLE_CLOCKS(START_OF_IDLE_CLOCKS)) manchester (
        .clk(clk), .rstN(rstN), .enableTX(enableTX), .dataTX(dataTX), .clockTX(clockTX),
        .driveLine(driveLine), .levelLine(levelLine), .busy(busy));

    NLPGen #(.PERIOD_CLOCKS(NLP_PERIOD_CLOCKS), .PULSE_CLOCKS(NLP_PULSE_CLOCKS)) linkPulses (
        .clk(clk), .rstN(rstN), .busy(busy), .pulse(pulseNLP));

    TXDriver driver (
        .clk(clk), .rstN(rstN), .driveLine(driveLine), .levelLine(levelLine), .pulseNLP(pulseNLP),
        .plusTD(plusTD), .minusTD(minusTD));
endmodule
