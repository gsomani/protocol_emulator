// Both halves of our 10BASE-T PHY for EthernetRecordingTb.cpp, which plays recordings of a real line (made on the
// board with EthRecorder, Fpga/Ethernet/Recordings) into the receive half and compares what the transmit half sends
// with them. The two halves share only the clock and reset, as in PioLoadTop.
`default_nettype none

module EthernetRecordingDut (
    input  logic       clk,                       // 120 MHz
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

    EthernetRX receive (
        .clk(clk), .rstN(rstN), .plusRX(plusRX), .minusRX(minusRX), .lineRX(lineRX),
        .dataRX(dataRX), .validRX(validRX), .clockRX(clockRX), .carrier(carrier));

    EthernetTX transmit (
        .clk(clk), .rstN(rstN), .enableTX(enableTX), .dataTX(dataTX), .clockTX(clockTX), .busy(busyTX),
        .plusTD(plusTD), .minusTD(minusTD));
endmodule
