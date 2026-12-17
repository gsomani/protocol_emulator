// Both halves of our 10BASE-T PHY for EthernetRecordingTb.cpp, which plays recordings of a real line (made on the
// board with EthRecorder, Fpga/Ethernet/Recordings) into the receive half and compares what the transmit half sends
// with them. The two halves share only the clock and reset, as in PioLoadTop.
`default_nettype none

module EthernetRecordingDut #(
    // the receiver's settings, see EthernetRX (the 60 MHz receiver of the ASIC: HALF_SAMPLES=1, CLOCKS_PER_BIT=6, ...);
    // and the transmitter's times follow PHY_MHZ (120, or 60: 3 clocks a half-bit), as in PioLoadTop
    parameter int PHY_MHZ        = 120,
    parameter bit HALF_SAMPLES   = 1'b0,
    parameter int CLOCKS_PER_BIT = 12,
    parameter int WINDOW         = 3,
    parameter int WINDOW_EARLY   = WINDOW,
    parameter int ACQUIRE_ERROR  = 2,
    parameter int LOOP_DIVIDE    = 16,
    parameter int FRACTION       = 32,
    parameter int HIGH_CLOCKS    = 20,
    parameter int MIN_PERIOD     = 40
) (
    input  logic       clk,                       // PHY_MHZ
    input  logic       rstN,
    // receive: the two wires as two input pins read them, and the MII out
    input  logic       plusRX,
    input  logic       minusRX,
    output logic [3:0] dataRX,
    output logic       validRX,
    output logic       clockRX,
    output logic       carrier,
    // transmit: the MII in, the two pads out
    input  logic       enableTX,
    input  logic [3:0] dataTX,
    output logic       clockTX,
    output logic       busyTX,
    output logic       plusTD,
    output logic       minusTD
);
    logic lineRX;

    EthernetRX #(.HALF_SAMPLES(HALF_SAMPLES), .CLOCKS_PER_BIT(CLOCKS_PER_BIT), .WINDOW(WINDOW), .WINDOW_EARLY(WINDOW_EARLY),
                 .ACQUIRE_ERROR(ACQUIRE_ERROR), .LOOP_DIVIDE(LOOP_DIVIDE), .FRACTION(FRACTION), .HIGH_CLOCKS(HIGH_CLOCKS),
                 .MIN_PERIOD(MIN_PERIOD)) receive (
        .clk(clk), .rstN(rstN), .plusRX(plusRX), .minusRX(minusRX), .lineRX(lineRX),
        .dataRX(dataRX), .validRX(validRX), .clockRX(clockRX), .carrier(carrier));

    EthernetTX #(.NLP_PERIOD_CLOCKS(16_000 * PHY_MHZ), .NLP_PULSE_CLOCKS(PHY_MHZ / 10), .CLOCKS_PER_HALF_BIT(PHY_MHZ / 20),
                 .START_OF_IDLE_CLOCKS(PHY_MHZ * 3 / 10)) transmit (
        .clk(clk), .rstN(rstN), .enableTX(enableTX), .dataTX(dataTX), .clockTX(clockTX), .busy(busyTX),
        .plusTD(plusTD), .minusTD(minusTD));
endmodule
