// The module name EthernetRX instantiates, for the single-clock proof of the chip's PHY: PairInputIdeal in place of PairInput
// (see PairInputIdeal.sv).
`default_nettype none

module PairInput #(
    parameter bit HALF_SAMPLES = 1'b0
) (
    input  logic clk,
    input  logic rstN,
    input  logic plusRX,
    input  logic minusRX,
    output logic lineRX,
    output logic lineHalf
);
    PairInputIdeal #(.HALF_SAMPLES(HALF_SAMPLES)) ideal (.*);
endmodule
