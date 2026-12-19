// PairInput (src/Ethernet/PairInput.sv) with the falling-edge flops replaced by what they are when the wires are ideal:
// for the single-clock proof of the chip's PHY (EthernetLoop.sby, bmc60 and cover60), which cannot hold a flop on the
// falling edge (multiclock on made every step take minutes).
//
// The proof's wires are ideal: the transmitter's flops drive them and they change only just after a rising edge. The
// falling-edge flops then sample, half a clock later, the value that the rising-edge sample takes one clock after that,
// so at a rising edge syncBN (two falling-edge flops deep) holds what syncA (one rising-edge flop deep) holds: the pair
// as it was one clock before. PairInputEquiv.sby proves that for any input that changes only on a rising edge, against
// the real module.
`default_nettype none

module PairInputIdeal #(
    parameter bit HALF_SAMPLES = 1'b0
) (
    input  logic clk,
    input  logic rstN,
    input  logic plusRX,
    input  logic minusRX,
    output logic lineRX,
    output logic lineHalf
);
    logic [1:0] syncA, syncB;
    always_ff @(posedge clk) begin
        syncA <= {plusRX, minusRX};
        syncB <= syncA;
    end

    function automatic logic hold(input logic last, input logic [1:0] wires);
        if (wires == 2'b10)      return 1'b1;
        else if (wires == 2'b01) return 1'b0;
        else                     return last;
    endfunction

    if (HALF_SAMPLES) begin : halfClock
        logic [1:0] syncBN;
        assign syncBN = syncA;                        // the falling-edge pair, for ideal wires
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
