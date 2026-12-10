// The receive half of the 10BASE-T PHY: the receive pair (one bit, from the differential input buffer) in, MII
// nibbles for the MAC out, at 120 MHz. ManchesterRX recovers the bits and the carrier, MIIRXAlign finds the start
// frame delimiter and passes the nibbles after it on with their own RX_CLK.
`default_nettype none

module EthernetRX (
    input  logic       clk,                       // 120 MHz
    input  logic       rstN,                      // synchronous to clk
    input  logic       plusRX,                    // RD+, asynchronous (an ordinary input pin)
    input  logic       minusRX,                   // RD-, asynchronous
    output logic       lineRX,                    // the pair as one bit (PairInput), for a test point
    output logic [3:0] dataRX,                    // MII RXD
    output logic       validRX,                   // MII RX_DV (0 at the extra RX_CLK rise that ends a frame)
    output logic       clockRX,                   // MII RX_CLK: one rise per nibble, one more at the end
    output logic       carrier                    // MII CRS
);
    logic bitValid, bitValue;

    PairInput pair (.clk(clk), .rstN(rstN), .plusRX(plusRX), .minusRX(minusRX), .lineRX(lineRX));

    ManchesterRX manchester (
        .clk(clk), .rstN(rstN), .lineRX(lineRX), .bitValid(bitValid), .bitValue(bitValue), .carrier(carrier));

    MIIRXAlign align (
        .clk(clk), .rstN(rstN), .bitValid(bitValid), .bitValue(bitValue), .carrier(carrier),
        .dataRX(dataRX), .validRX(validRX), .clockRX(clockRX));
endmodule
