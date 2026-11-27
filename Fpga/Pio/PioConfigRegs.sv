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
//   8 outCount            25 padOeInvert: bit n inverts the output enable of pad n (open drain)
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
    output logic [31:0] pinsDirInit,
    output logic [7:0]  padOeInvert
);
    always_ff @(posedge clk) begin
        if (!rstN) begin
            wrapBottom <= 0;   wrapTop <= 31;
            sideSetCount <= 0; sideSetOpt <= 1'b0;  sideSetPindirs <= 1'b0;
            clkDivInt <= 1;   clkDivFrac <= 0;
            inBase <= 0;       outBase <= 0;     outCount <= 0;
            setBase <= 0;      setCount <= 0;    sideBase <= 0;   jmpPin <= 0;
            inShiftRight <= 1'b1; outShiftRight <= 1'b1;
            autoPush <= 1'b0;     autoPull <= 1'b0;
            pushThresh <= 0;   pullThresh <= 0;
            statusSel <= 1'b0;    statusN <= 0;
            pinsOutInit <= 0; pinsDirInit <= 0;  padOeInvert <= 0;
        end else if (cfgWrEn) begin
            case (cfgAddr)
                0:  wrapBottom <= cfgData[4:0];
                1:  wrapTop    <= cfgData[4:0];
                2:  begin
                    sideSetCount   <= cfgData[2:0];
                    sideSetOpt     <= cfgData[3];
                    sideSetPindirs <= cfgData[4];
                end
                3:  clkDivInt[7:0]  <= cfgData;
                4:  clkDivInt[15:8] <= cfgData;
                5:  clkDivFrac <= cfgData;
                6:  inBase     <= cfgData[4:0];
                7:  outBase    <= cfgData[4:0];
                8:  outCount   <= cfgData[5:0];
                9:  setBase    <= cfgData[4:0];
                10: setCount   <= cfgData[2:0];
                11: sideBase   <= cfgData[4:0];
                12: jmpPin     <= cfgData[4:0];
                13: begin
                    inShiftRight  <= cfgData[0];
                    outShiftRight <= cfgData[1];
                    autoPush      <= cfgData[2];
                    autoPull      <= cfgData[3];
                end
                14: pushThresh <= cfgData[4:0];
                15: pullThresh <= cfgData[4:0];
                16: pinsOutInit[7:0]   <= cfgData;
                17: pinsOutInit[15:8]  <= cfgData;
                18: pinsOutInit[23:16] <= cfgData;
                19: pinsOutInit[31:24] <= cfgData;
                20: pinsDirInit[7:0]   <= cfgData;
                21: pinsDirInit[15:8]  <= cfgData;
                22: pinsDirInit[23:16] <= cfgData;
                23: pinsDirInit[31:24] <= cfgData;
                24: begin
                    statusSel <= cfgData[0];
                    statusN   <= cfgData[4:1];
                end
                25: padOeInvert <= cfgData;
                default: ;
            endcase
        end
    end
endmodule
