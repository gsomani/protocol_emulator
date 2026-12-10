// 16.8 fractional clock divider: tick pulses once every (clkDivInt + clkDivFrac/256)
// clocks while enabled. The period alternates between N and N+1 to average the fraction.
// divPeriod has a 17th bit: at clkDivInt = 65535 the long period is 65536 clocks (with 16 bits it wrapped to 0, a one-clock period;
// found by the formal proof, Formal/PioClockDividerFormal.sv).
`default_nettype none

module PioClockDivider (
    input  logic        clk,
    input  logic        rstN,
    input  logic        enable,
    PioClockCfgIf.user  clkCfg,
    output logic        tick
);
    logic [15:0] divCnt;
    logic [16:0] divPeriod;
    logic [7:0]  fracAcc;
    logic [8:0]  fracSum;
    assign fracSum = {1'b0, fracAcc} + {1'b0, clkCfg.clkDivFrac};

    assign tick = enable && (({1'b0, divCnt} + 17'd1) >= divPeriod);

    always_ff @(posedge clk) begin
        if (!rstN || !enable) begin
            divCnt    <= 0;
            fracAcc   <= 0;
            divPeriod <= {1'b0, clkCfg.clkDivInt};
        end else if (tick) begin
            divCnt    <= 0;
            fracAcc   <= fracSum[7:0];
            divPeriod <= {1'b0, clkCfg.clkDivInt} + {16'(0), fracSum[8]};
        end else begin
            divCnt <= divCnt + 1;
        end
    end
endmodule
