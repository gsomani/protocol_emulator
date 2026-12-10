// Step 0 of the 10BASE-T work: logic in the 120 MHz domain, so that nextpnr times that clock, and two outputs to
// check the PLL on the board until the PHY takes its place.
//   slow: 120 MHz / 2^27, a 0.89 Hz square wave (0.56 s high, 0.56 s low): a multimeter or an LED shows it runs,
//         and the period says which clock it is (at 27 MHz it would be 4.97 s)
//   fast: 120 MHz / 16 = 7.5 MHz, to measure with a scope or frequency counter
// The 27-bit counter is about the size of the link-pulse timer (16 ms = 1.92 million clocks, 21 bits) that the
// PHY will have, so its timing is a first estimate of the PHY's.
`default_nettype none

module EthernetClockProbe (
    input  logic clk120,
    input  logic rst120N,
    output logic slow,
    output logic fast
);
    logic [26:0] count;
    always_ff @(posedge clk120) begin
        if (!rst120N) count <= '0;
        else          count <= count + 1'b1;
    end
    assign slow = count[26];
    assign fast = count[3];
endmodule
