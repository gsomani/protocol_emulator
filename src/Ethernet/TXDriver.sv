// The transmit pair: the line state of the frame (ManchesterTX) or a link pulse (NLPGen) on two pads driven in
// antiphase, each through a series resistor into TD+ and TD- of the magnetics (HR911105A pins 1 and 2).
//   positive: plusTD = 1, minusTD = 0
//   negative: plusTD = 0, minusTD = 1
//   idle:     both 0, no voltage across the transformer (and no DC through its winding)
// Both outputs come from flops on the same clock, so the two pads change together; never both 1.
`default_nettype none

module TXDriver (
    input  logic clk,                             // 120 MHz
    input  logic rstN,
    input  logic driveLine,                       // from ManchesterTX
    input  logic levelLine,
    input  logic pulseNLP,                        // from NLPGen; never while driveLine is high
    output logic plusTD,
    output logic minusTD
);
    logic drive, level;
    assign drive = driveLine || pulseNLP;
    assign level = driveLine ? levelLine : 1'b1;  // a link pulse is positive

    always_ff @(posedge clk) begin
        if (!rstN) begin
            plusTD  <= 1'b0;
            minusTD <= 1'b0;
        end else begin
            plusTD  <= drive && level;
            minusTD <= drive && !level;
        end
    end
endmodule
