// 16.8 fractional clock divider: tick pulses once every (clkDivInt + clkDivFrac/256)
// clocks while enabled. The period alternates between N and N+1 to average the fraction.
`default_nettype none

module PioClockDivider (
    input  logic        clk,
    input  logic        rstN,
    input  logic        enable,
    input  logic [15:0] clkDivInt,
    input  logic [7:0]  clkDivFrac,
    output logic        tick
);
    logic [15:0] divCnt, divPeriod;
    logic [7:0]  fracAcc;
    logic [8:0]  fracSum;
    assign fracSum = {1'b0, fracAcc} + {1'b0, clkDivFrac};

    assign tick = enable && (({1'b0, divCnt} + 17'd1) >= {1'b0, divPeriod});

    always_ff @(posedge clk) begin
        if (!rstN || !enable) begin
            divCnt    <= 16'd0;
            fracAcc   <= 8'd0;
            divPeriod <= clkDivInt;
        end else if (tick) begin
            divCnt    <= 16'd0;
            fracAcc   <= fracSum[7:0];
            divPeriod <= clkDivInt + {15'd0, fracSum[8]};
        end else begin
            divCnt <= divCnt + 16'd1;
        end
    end
endmodule
