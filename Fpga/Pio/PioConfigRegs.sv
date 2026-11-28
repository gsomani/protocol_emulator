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
    PioConfigIf.regs    cfg
);
    always_ff @(posedge clk) begin
        if (!rstN) begin
            cfg.wrapBottom <= 0;   cfg.wrapTop <= 31;
            cfg.sideSetCount <= 0; cfg.sideSetOpt <= 1'b0;  cfg.sideSetPindirs <= 1'b0;
            cfg.clkDivInt <= 1;   cfg.clkDivFrac <= 0;
            cfg.inBase <= 0;       cfg.outBase <= 0;     cfg.outCount <= 0;
            cfg.setBase <= 0;      cfg.setCount <= 0;    cfg.sideBase <= 0;   cfg.jmpPin <= 0;
            cfg.inShiftRight <= 1'b1; cfg.outShiftRight <= 1'b1;
            cfg.autoPush <= 1'b0;     cfg.autoPull <= 1'b0;
            cfg.pushThresh <= 0;   cfg.pullThresh <= 0;
            cfg.statusSel <= 1'b0;    cfg.statusN <= 0;
            cfg.pinsOutInit <= 0; cfg.pinsDirInit <= 0;  cfg.padOeInvert <= 0;
        end else if (cfgWr.wrEn) begin
            case (cfgWr.addr)
                0:  cfg.wrapBottom <= cfgWr.data[4:0];
                1:  cfg.wrapTop    <= cfgWr.data[4:0];
                2:  begin
                    cfg.sideSetCount   <= cfgWr.data[2:0];
                    cfg.sideSetOpt     <= cfgWr.data[3];
                    cfg.sideSetPindirs <= cfgWr.data[4];
                end
                3:  cfg.clkDivInt[7:0]  <= cfgWr.data;
                4:  cfg.clkDivInt[15:8] <= cfgWr.data;
                5:  cfg.clkDivFrac <= cfgWr.data;
                6:  cfg.inBase     <= cfgWr.data[4:0];
                7:  cfg.outBase    <= cfgWr.data[4:0];
                8:  cfg.outCount   <= cfgWr.data[5:0];
                9:  cfg.setBase    <= cfgWr.data[4:0];
                10: cfg.setCount   <= cfgWr.data[2:0];
                11: cfg.sideBase   <= cfgWr.data[4:0];
                12: cfg.jmpPin     <= cfgWr.data[4:0];
                13: begin
                    cfg.inShiftRight  <= cfgWr.data[0];
                    cfg.outShiftRight <= cfgWr.data[1];
                    cfg.autoPush      <= cfgWr.data[2];
                    cfg.autoPull      <= cfgWr.data[3];
                end
                14: cfg.pushThresh <= cfgWr.data[4:0];
                15: cfg.pullThresh <= cfgWr.data[4:0];
                16: cfg.pinsOutInit[7:0]   <= cfgWr.data;
                17: cfg.pinsOutInit[15:8]  <= cfgWr.data;
                18: cfg.pinsOutInit[23:16] <= cfgWr.data;
                19: cfg.pinsOutInit[31:24] <= cfgWr.data;
                20: cfg.pinsDirInit[7:0]   <= cfgWr.data;
                21: cfg.pinsDirInit[15:8]  <= cfgWr.data;
                22: cfg.pinsDirInit[23:16] <= cfgWr.data;
                23: cfg.pinsDirInit[31:24] <= cfgWr.data;
                24: begin
                    cfg.statusSel <= cfgWr.data[0];
                    cfg.statusN   <= cfgWr.data[4:1];
                end
                25: cfg.padOeInvert <= cfgWr.data;
                default: ;
            endcase
        end
    end
endmodule
