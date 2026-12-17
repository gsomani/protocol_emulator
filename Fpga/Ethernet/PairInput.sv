// The 10BASE-T receive pair as two ordinary 3.3 V inputs, one per wire, made into one line bit at 120 MHz.
//
// The GW2A's differential input buffers do not work with the open-source toolchain: on the board (2026-12-11) both
// the emulated (ELVDS_IBUF, C12/B12) and the true one (TLVDS_IBUF, D14/E15) gave 0 whatever the pair did, while plain
// inputs on the same pins followed it. So each wire goes through its own input threshold (about 1.4-1.5 V) and the
// logic combines the two bits: RD+ high and RD- low is a 1, RD+ low and RD- high a 0, and anything else (both high,
// both low) keeps the line as it was. A change therefore needs both wires to cross the threshold in opposite
// directions, as a Manchester transition does; noise on one wire, or on both together, cannot make one. Checked on the
// board (2026-12-11) with the pins wired to 3.3 V and ground: both changes and both holds as above.
//
// It needs a signal that swings each wire past the threshold: with the receive centre tap biased near it (about
// 1.4 V), a 10BASE-T transmitter's +-1.25 V on each wire after a short cable does; the attenuation of a long cable
// would not. An idle line (both wires at the bias) reads as anything, which the squelch in ManchesterRX handles.
`default_nettype none

module PairInput #(
    parameter bit HALF_SAMPLES = 1'b0             // 1: lineHalf too, the pair as the falling edge of the clock sees it
) (
    input  logic clk,                             // 120 MHz
    input  logic rstN,
    input  logic plusRX,                          // RD+, asynchronous
    input  logic minusRX,                         // RD-, asynchronous
    output logic lineRX,                          // 1 = RD+ above RD-, from a flop
    output logic lineHalf                         // the pair half a clock after lineRX's sample (HALF_SAMPLES; else 0)
);
    // two flops into this domain for each wire; the two may settle a clock apart, which only delays a change
    logic [1:0] syncA, syncB;
    always_ff @(posedge clk) begin
        syncA <= {plusRX, minusRX};
        syncB <= syncA;
    end

    // the pair's value after a sample: the wires opposite give it, otherwise it keeps the last
    function automatic logic hold(input logic last, input logic [1:0] wires);
        if (wires == 2'b10)      return 1'b1;
        else if (wires == 2'b01) return 1'b0;
        else                     return last;
    endfunction

    if (HALF_SAMPLES) begin : halfClock
        // Two samples a clock: the wires on the rising edge (syncB, as above) and half a clock later, on the falling edge
        // (two falling-edge flops, syncBN). One value is kept over both, in time order (the falling-edge sample, then the next
        // rising-edge one): lineRX is the value after the rising-edge sample and lineHalf the value after the falling-edge one
        // half a clock after it, so a pulse that only one of the two catches still gives its two edges.
        logic [1:0] syncAN, syncBN;
        always_ff @(negedge clk) begin
            syncAN <= {plusRX, minusRX};
            syncBN <= syncAN;
        end
        logic risingValue;
        assign risingValue = hold(lineHalf, syncB);
        always_ff @(posedge clk) begin
            if (!rstN) begin
                lineRX   <= 1'b0;
                lineHalf <= 1'b0;
            end else begin
                lineRX   <= risingValue;
                lineHalf <= hold(risingValue, syncBN);
            end
        end
    end else begin : wholeClocks
        always_ff @(posedge clk) begin
            if (!rstN) lineRX <= 1'b0;
            else       lineRX <= hold(lineRX, syncB);
        end
        assign lineHalf = 1'b0;
    end
endmodule
