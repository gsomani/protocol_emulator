// Normal link pulses (NLP, IEEE 802.3 clause 14.2.1.1): while the transmitter is idle, a positive pulse of 100 ns
// every 16 ms (8-24 ms allowed). A partner shows the link up only while it sees them; one that sees only NLPs, no
// auto-negotiation bursts, falls back to 10 Mb/s half duplex.
//
// The timer restarts whenever a frame is on the line (busy), so the first pulse comes 16 ms after the line went
// idle; after reset too.
`default_nettype none

module NLPGen #(
    parameter int PERIOD_CLOCKS = 1_920_000,      // 16 ms at 120 MHz
    parameter int PULSE_CLOCKS  = 12              // 100 ns
) (
    input  logic clk,                             // 120 MHz
    input  logic rstN,
    input  logic busy,                            // a frame is on the line: no pulse, restart the timer
    output logic pulse
);
    localparam int COUNT_BITS = $clog2(PERIOD_CLOCKS);

    logic [COUNT_BITS-1:0] count;
    always_ff @(posedge clk) begin
        if (!rstN || busy || count == COUNT_BITS'(PERIOD_CLOCKS - 1)) count <= '0;
        else                                                          count <= count + 1'b1;
    end
    // the last PULSE_CLOCKS of the period
    assign pulse = !busy && count >= COUNT_BITS'(PERIOD_CLOCKS - PULSE_CLOCKS);
endmodule
