// The core's clock on the chip: the 60 MHz chip clock divided by 2 (30 MHz, what the engines and USB low speed need), and the core's reset.
// The 10BASE-T PHY runs on the chip clock itself (6 clocks a bit).
//
// The divider is a toggle flop, held low while rstN is low. Every flop of the core resets synchronously, so it needs clock edges
// while its reset is asserted: the reset of the core is the chip's reset delayed by RESET_CLOCKS chip clocks (the divider runs
// for that long with the core still in reset) and then synchronised to the divided clock. The SDC (src/PioAsic.sdc) declares the
// flop's output as a generated clock, divided by 2 from the clk port: placement, CTS and timing treat it as a clock.
`default_nettype none

module ClockHalf #(
    parameter int RESET_CLOCKS = 6
) (
    input  logic clk,
    input  logic rstN,         // synchronous to clk
    output logic clkHalf,
    output logic rstHalfN,     // synchronous to clkHalf; low while rstN is low and for RESET_CLOCKS clocks after
    output logic bootN         // on clk: low while rstN is low and for RESET_CLOCKS clocks after, known as soon as rstN has been low that long
);
    always_ff @(posedge clk) begin
        if (!rstN) clkHalf <= 1'b0;
        else       clkHalf <= !clkHalf;
    end

    // rstN into the shift register: all zero after RESET_CLOCKS clocks of reset, the one comes out RESET_CLOCKS later
    logic [RESET_CLOCKS-1:0] delay;
    always_ff @(posedge clk) delay <= {delay[RESET_CLOCKS-2:0], rstN};

    logic [1:0] sync;
    always_ff @(posedge clkHalf) sync <= {sync[0], delay[RESET_CLOCKS-1]};
    assign rstHalfN = sync[1];
    // clkHalf stands still while rstN is low, so the core's flops (the UART transmitter's too) are only reset a few clocks after rstN
    // is released. bootN lets the top level keep the UART output high until then: at 3 Mbaud a 0.5 us low would be a start bit.
    assign bootN = delay[RESET_CLOCKS-1];
endmodule
