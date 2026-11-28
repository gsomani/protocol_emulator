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
    WritePortIf.target  cfgWr,           // configuration byte write
    PioProgramCfgIf.regs progCfg,
    PioClockCfgIf.regs   clkCfg,
    PioPinCfgIf.regs     pinCfg,
    PioShiftCfgIf.regs   shiftCfg
);
    always_ff @(posedge clk) begin
        if (!rstN) begin
            progCfg.wrapBottom <= 0;   progCfg.wrapTop <= 31;
            progCfg.sideSetCount <= 0; progCfg.sideSetOpt <= 1'b0;  progCfg.sideSetPindirs <= 1'b0;
            clkCfg.clkDivInt <= 1;   clkCfg.clkDivFrac <= 0;
            pinCfg.inBase <= 0;       pinCfg.outBase <= 0;     pinCfg.outCount <= 0;
            pinCfg.setBase <= 0;      pinCfg.setCount <= 0;    pinCfg.sideBase <= 0;   pinCfg.jmpPin <= 0;
            shiftCfg.inShiftRight <= 1'b1; shiftCfg.outShiftRight <= 1'b1;
            shiftCfg.autoPush <= 1'b0;     shiftCfg.autoPull <= 1'b0;
            shiftCfg.pushThresh <= 0;   shiftCfg.pullThresh <= 0;
            shiftCfg.statusSel <= 1'b0;    shiftCfg.statusN <= 0;
            pinCfg.pinsOutInit <= 0; pinCfg.pinsDirInit <= 0;  pinCfg.padOeInvert <= 0;
        end else if (cfgWr.wrEn) begin
            case (cfgWr.addr)
                0:  progCfg.wrapBottom <= cfgWr.data[4:0];
                1:  progCfg.wrapTop    <= cfgWr.data[4:0];
                2:  begin
                    progCfg.sideSetCount   <= cfgWr.data[2:0];
                    progCfg.sideSetOpt     <= cfgWr.data[3];
                    progCfg.sideSetPindirs <= cfgWr.data[4];
                end
                3:  clkCfg.clkDivInt[7:0]  <= cfgWr.data;
                4:  clkCfg.clkDivInt[15:8] <= cfgWr.data;
                5:  clkCfg.clkDivFrac <= cfgWr.data;
                6:  pinCfg.inBase     <= cfgWr.data[4:0];
                7:  pinCfg.outBase    <= cfgWr.data[4:0];
                8:  pinCfg.outCount   <= cfgWr.data[5:0];
                9:  pinCfg.setBase    <= cfgWr.data[4:0];
                10: pinCfg.setCount   <= cfgWr.data[2:0];
                11: pinCfg.sideBase   <= cfgWr.data[4:0];
                12: pinCfg.jmpPin     <= cfgWr.data[4:0];
                13: begin
                    shiftCfg.inShiftRight  <= cfgWr.data[0];
                    shiftCfg.outShiftRight <= cfgWr.data[1];
                    shiftCfg.autoPush      <= cfgWr.data[2];
                    shiftCfg.autoPull      <= cfgWr.data[3];
                end
                14: shiftCfg.pushThresh <= cfgWr.data[4:0];
                15: shiftCfg.pullThresh <= cfgWr.data[4:0];
                16: pinCfg.pinsOutInit[7:0]   <= cfgWr.data;
                17: pinCfg.pinsOutInit[15:8]  <= cfgWr.data;
                18: pinCfg.pinsOutInit[23:16] <= cfgWr.data;
                19: pinCfg.pinsOutInit[31:24] <= cfgWr.data;
                20: pinCfg.pinsDirInit[7:0]   <= cfgWr.data;
                21: pinCfg.pinsDirInit[15:8]  <= cfgWr.data;
                22: pinCfg.pinsDirInit[23:16] <= cfgWr.data;
                23: pinCfg.pinsDirInit[31:24] <= cfgWr.data;
                24: begin
                    shiftCfg.statusSel <= cfgWr.data[0];
                    shiftCfg.statusN   <= cfgWr.data[4:1];
                end
                25: pinCfg.padOeInvert <= cfgWr.data;
                default: ;
            endcase
        end
    end
endmodule
