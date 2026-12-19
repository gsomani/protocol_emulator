// The real PairInput (falling-edge flops) against PairInputIdeal, for wires that change only on a rising edge, as the
// transmitter's flops make them in EthernetLoopFormal. Run with multiclock on: clk is a free input, so both edges happen.
// The wires are registered on the rising edge (so they are stable at the falling edge), and the reset is held for the
// first clocks so that the flops of the two (which have no reset) hold the same: after that lineRX and lineHalf must be equal
// on every clock.
`default_nettype none

module PairInputEquivFormal (
    input logic clk,
    input logic rstN,
    input logic plusIn,
    input logic minusIn
);
    logic plusRX, minusRX;
    always_ff @(posedge clk) begin
        plusRX  <= plusIn;
        minusRX <= minusIn;
    end

    logic lineRX, lineHalf, idealRX, idealHalf;
    PairInput      #(.HALF_SAMPLES(1'b1)) real_  (.clk(clk), .rstN(rstN), .plusRX(plusRX), .minusRX(minusRX), .lineRX(lineRX), .lineHalf(lineHalf));
    PairInputIdeal #(.HALF_SAMPLES(1'b1)) ideal  (.clk(clk), .rstN(rstN), .plusRX(plusRX), .minusRX(minusRX), .lineRX(idealRX), .lineHalf(idealHalf));

    // reset low for the first four rising edges, free afterwards (but low only for good reasons: held high once released)
    logic [2:0] risen = 3'd0;
    logic       released = 1'b0;
    always_ff @(posedge clk) begin
        if (risen != 3'd7) risen <= risen + 3'd1;
        if (risen == 3'd4) released <= 1'b1;
    end
    always_comb begin
        if (!released) assume (!rstN);
        else           assume (rstN);
    end

    always_ff @(posedge clk) begin
        if (released && risen > 3'd5) begin
            assert (lineRX == idealRX);
            assert (lineHalf == idealHalf);
        end
    end
endmodule
