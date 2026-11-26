// Configuration registers for one PIO state machine. ProgramLoader writes them a
// byte at a time (cfgAddr selects the byte); the outputs drive PioBlock directly.
//
//   0 wrapBottom           9 setBase              16-19 pinsOutInit (little endian)
//   1 wrapTop             10 setCount             20-23 pinsDirInit (little endian)
//   2 side-set: [2:0] count (includes the enable bit when optional), [3] optional, [4] pindirs
//   3 clkDivInt low       11 sideBase             24 status: [0] statusSel, [4:1] statusN
//   4 clkDivInt high      12 jmpPin
//   5 clkDivFrac          13 shift flags: [0] inShiftRight, [1] outShiftRight, [2] autoPush, [3] autoPull
//   6 inBase              14 pushThresh (0 = 32)
//   7 outBase             15 pullThresh (0 = 32)
//   8 outCount
// Reset values are the RP2040 defaults (wrap 0..31, shift right, divide 1).
`default_nettype none

module PioConfigRegs (
    input  logic        clk,
    input  logic        rstN,
    input  logic        cfgWrEn,
    input  logic [4:0]  cfgAddr,
    input  logic [7:0]  cfgData,

    output logic [4:0]  wrapBottom,
    output logic [4:0]  wrapTop,
    output logic [2:0]  sideSetCount,
    output logic        sideSetOpt,
    output logic        sideSetPindirs,
    output logic [15:0] clkDivInt,
    output logic [7:0]  clkDivFrac,
    output logic [4:0]  inBase,
    output logic [4:0]  outBase,
    output logic [5:0]  outCount,
    output logic [4:0]  setBase,
    output logic [2:0]  setCount,
    output logic [4:0]  sideBase,
    output logic [4:0]  jmpPin,
    output logic        inShiftRight,
    output logic        outShiftRight,
    output logic        autoPush,
    output logic        autoPull,
    output logic [4:0]  pushThresh,
    output logic [4:0]  pullThresh,
    output logic        statusSel,
    output logic [3:0]  statusN,
    output logic [31:0] pinsOutInit,
    output logic [31:0] pinsDirInit
);
    always_ff @(posedge clk) begin
        if (!rstN) begin
            wrapBottom <= 5'd0;   wrapTop <= 5'd31;
            sideSetCount <= 3'd0; sideSetOpt <= 1'b0;  sideSetPindirs <= 1'b0;
            clkDivInt <= 16'd1;   clkDivFrac <= 8'd0;
            inBase <= 5'd0;       outBase <= 5'd0;     outCount <= 6'd0;
            setBase <= 5'd0;      setCount <= 3'd0;    sideBase <= 5'd0;   jmpPin <= 5'd0;
            inShiftRight <= 1'b1; outShiftRight <= 1'b1;
            autoPush <= 1'b0;     autoPull <= 1'b0;
            pushThresh <= 5'd0;   pullThresh <= 5'd0;
            statusSel <= 1'b0;    statusN <= 4'd0;
            pinsOutInit <= 32'd0; pinsDirInit <= 32'd0;
        end else if (cfgWrEn) begin
            case (cfgAddr)
                5'd0:  wrapBottom <= cfgData[4:0];
                5'd1:  wrapTop    <= cfgData[4:0];
                5'd2:  begin
                    sideSetCount   <= cfgData[2:0];
                    sideSetOpt     <= cfgData[3];
                    sideSetPindirs <= cfgData[4];
                end
                5'd3:  clkDivInt[7:0]  <= cfgData;
                5'd4:  clkDivInt[15:8] <= cfgData;
                5'd5:  clkDivFrac <= cfgData;
                5'd6:  inBase     <= cfgData[4:0];
                5'd7:  outBase    <= cfgData[4:0];
                5'd8:  outCount   <= cfgData[5:0];
                5'd9:  setBase    <= cfgData[4:0];
                5'd10: setCount   <= cfgData[2:0];
                5'd11: sideBase   <= cfgData[4:0];
                5'd12: jmpPin     <= cfgData[4:0];
                5'd13: begin
                    inShiftRight  <= cfgData[0];
                    outShiftRight <= cfgData[1];
                    autoPush      <= cfgData[2];
                    autoPull      <= cfgData[3];
                end
                5'd14: pushThresh <= cfgData[4:0];
                5'd15: pullThresh <= cfgData[4:0];
                5'd16: pinsOutInit[7:0]   <= cfgData;
                5'd17: pinsOutInit[15:8]  <= cfgData;
                5'd18: pinsOutInit[23:16] <= cfgData;
                5'd19: pinsOutInit[31:24] <= cfgData;
                5'd20: pinsDirInit[7:0]   <= cfgData;
                5'd21: pinsDirInit[15:8]  <= cfgData;
                5'd22: pinsDirInit[23:16] <= cfgData;
                5'd23: pinsDirInit[31:24] <= cfgData;
                5'd24: begin
                    statusSel <= cfgData[0];
                    statusN   <= cfgData[4:1];
                end
                default: ;
            endcase
        end
    end
endmodule
