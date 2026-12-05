// Formal checker for PioClockDivider: the divider under test against a reference that is plainly right, with a free setting.
//
// Reference: a phase accumulator in 1/256 clock units. Every clock adds 256; when it reaches the period P = 256 * clkDivInt + clkDivFrac
// it ticks and P is taken off. So the ticks fall exactly where the ideal time crosses a multiple of the period: the k-th tick comes
// k * clkDivInt + floor((k - 1) * clkDivFrac / 256) clocks after enable (the start value 255 + clkDivFrac sets that phase, the
// divider's own). Checked: tick == the reference's tick on every clock, for every setting with clkDivInt >= 1 (the host tool
// refuses a divider below 1), held while the engine runs (the loader writes the settings only while it is stopped).
//
// Proved without a bound (k-induction): the invariant relating the accumulator to the divider's counters is stated below.
`default_nettype none

module PioClockDividerFormal (
    input  logic        clk,
    input  logic        rstN,
    input  logic        enable,
    input  logic [15:0] clkDivInt,
    input  logic [7:0]  clkDivFrac
);
    PioClockCfgIf clkCfg ();
    assign clkCfg.clkDivInt  = clkDivInt;
    assign clkCfg.clkDivFrac = clkDivFrac;

    logic        tick;
    PioClockDivider dut (.clk, .rstN, .enable, .clkCfg(clkCfg.user), .tick);
    // the divider's state (hierarchical references, read_slang)
    logic [15:0] fDivCnt;
    logic [16:0] fDivPeriod;
    logic [7:0]  fFracAcc;
    assign fDivCnt    = dut.divCnt;
    assign fDivPeriod = dut.divPeriod;
    assign fFracAcc   = dut.fracAcc;

    // ---- the setting: at least 1, and constant while running ----
    logic running, pastValid = 1'b0;
    assign running = rstN && enable;
    logic [15:0] prevInt;
    logic [7:0]  prevFrac;
    always_ff @(posedge clk) begin
        pastValid   <= 1'b1;
        prevInt     <= clkDivInt;
        prevFrac    <= clkDivFrac;
    end
    always_comb begin
        if (!pastValid) assume (!rstN);
        assume (clkDivInt >= 16'd1);
        // the divider takes the setting on the last clock before it runs, so it must already be there then (the loader writes it at
        // least a byte time before it starts the engine)
        if (pastValid && running) assume (clkDivInt == prevInt && clkDivFrac == prevFrac);
    end

    // ---- reference ----
    localparam int ACC_W = 26;
    logic [ACC_W-1:0] acc, period, accStep;
    logic             refTick, firstPeriod;
    assign period  = {2'b0, clkDivInt, clkDivFrac};
    assign accStep = acc + ACC_W'(256);
    assign refTick = running && (accStep >= period);

    always_ff @(posedge clk) begin
        if (!running) begin
            acc         <= ACC_W'(255) + ACC_W'(clkDivFrac);
            firstPeriod <= 1'b1;
        end else if (refTick) begin
            acc         <= accStep - period;
            firstPeriod <= 1'b0;
        end else begin
            acc         <= accStep;
        end
    end

    // ---- properties ----
    logic [7:0] prevPhase;
    assign prevPhase = fFracAcc - clkDivFrac;
    always_comb begin
        if (pastValid) begin
            if (rstN) assert (tick == refTick);    // (tick does not look at rstN; the engine is held in reset then, so it is unused)

            // induction invariant: the accumulator in terms of the divider's state. In the first period after enable it counts 256 a clock from
            // 255 + clkDivFrac. After k ticks fracAcc = k * clkDivFrac mod 256; with f = (k - 1) * clkDivFrac mod 256 (fracAcc - clkDivFrac) it counts
            // from 255 - f, and this period has the extra clock when f + clkDivFrac carried.
            if (running) begin
                assert (17'(fDivCnt) < fDivPeriod);
                if (firstPeriod) begin
                    assert (fDivPeriod == 17'(clkDivInt) && fFracAcc == 8'd0);
                    assert (acc == ACC_W'(256) * ACC_W'(fDivCnt) + ACC_W'(255) + ACC_W'(clkDivFrac));
                end else begin
                    assert (fDivPeriod == 17'(clkDivInt) + 17'({1'b0, prevPhase} + {1'b0, clkDivFrac} >= 9'd256));
                    assert (acc == ACC_W'(256) * ACC_W'(fDivCnt) + ACC_W'(255) - ACC_W'(prevPhase));
                end
            end
        end
    end

    // ---- reachability (bounded: the long settings are covered by the unbounded proof, not by these) ----
    always_comb begin
        cover (pastValid && running && tick && !firstPeriod && fDivPeriod == 17'(clkDivInt) + 17'd1);   // a long period of a fractional divider
        cover (pastValid && running && tick && !firstPeriod && clkDivInt >= 16'd3 && clkDivFrac != 0);  // a later tick of a slow fractional one
    end
endmodule
