// The receive half of the 10BASE-T PHY: the receive pair (one bit, from the differential input buffer) in, MII
// nibbles for the MAC out, at 120 MHz. ManchesterRX recovers the bits and the carrier, MIIRXAlign finds the start
// frame delimiter and passes the nibbles after it on with their own RX_CLK.
`default_nettype none

module EthernetRX #(
    parameter bit HALF_SAMPLES   = 1'b0,          // ManchesterRX takes two samples a clock (60 MHz: 6 clocks a bit)
    parameter int CLOCKS_PER_BIT = 12,            // 120 MHz / 10 MHz (60 MHz: 6)
    parameter int WINDOW         = 3,             // ManchesterRX's mid-bit window, in clocks
    parameter int WINDOW_EARLY   = WINDOW,        // ... and before it
    parameter int ACQUIRE_ERROR  = 2,             // ManchesterRX's preamble tolerance, in clocks
    parameter int LOOP_DIVIDE    = 16,            // ManchesterRX's loop gain
    parameter int FRACTION       = 32,            // ManchesterRX's phase steps a clock
    parameter int HIGH_CLOCKS    = 20,            // MIIRXAlign's RX_CLK high time, in clocks
    parameter int MIN_PERIOD     = 40             // MIIRXAlign's clocks between two RX_CLK rises
) (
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

    logic lineHalf;
    PairInput #(.HALF_SAMPLES(HALF_SAMPLES)) pair (
        .clk(clk), .rstN(rstN), .plusRX(plusRX), .minusRX(minusRX), .lineRX(lineRX), .lineHalf(lineHalf));

    ManchesterRX #(.HALF_SAMPLES(HALF_SAMPLES), .CLOCKS_PER_BIT(CLOCKS_PER_BIT), .WINDOW(WINDOW), .WINDOW_EARLY(WINDOW_EARLY), .ACQUIRE_ERROR(ACQUIRE_ERROR),
                  .LOOP_DIVIDE(LOOP_DIVIDE), .FRACTION(FRACTION)) manchester (
        .clk(clk), .rstN(rstN), .lineRX(lineRX), .lineHalf(lineHalf), .bitValid(bitValid), .bitValue(bitValue), .carrier(carrier));

    MIIRXAlign #(.HIGH_CLOCKS(HIGH_CLOCKS), .MIN_PERIOD(MIN_PERIOD)) align (
        .clk(clk), .rstN(rstN), .bitValid(bitValid), .bitValue(bitValue), .carrier(carrier),
        .dataRX(dataRX), .validRX(validRX), .clockRX(clockRX));
endmodule
