// Configuration registers for one PIO state machine. ProgramLoader writes them a
// byte at a time (cfgAddr selects the byte); the outputs drive PioBlock directly.
//
//   0 wrapBottom           9 setBase              16-19 pinsOutInit (little endian)
//   1 wrapTop             10 setCount             20-23 pinsDirInit (little endian)
//   2 side-set: [2:0] count (includes the enable bit when optional), [3] optional, [4] pindirs, [5] relativeJumps
//     (JMP's address field is a signed offset from the jump, not an absolute address: programs longer than 32 words)
//   3 clkDivInt low       11 sideBase             24 status: [0] statusSel, [4:1] statusN
//   4 clkDivInt high      12 jmpPin
//   5 clkDivFrac          13 shift flags: [0] inShiftRight, [1] outShiftRight, [2] autoPush, [3] autoPull, [4] joinRx
//   6 inBase              14 pushThresh (0 = 32)
//   7 outBase             15 pullThresh (0 = 32)
//   8 outCount            25 padOeInvert: bit n inverts the output enable of pad n (open drain)
//  26 CRC unit: [5] reflected, [6] feedIn, [7] feedOut      (status, byte 24: [0] and [5] are statusSel)
//  27-30 crcPoly, 31-34 crcInit, 35-38 crcXorOut, 39-42 crcResidue (little endian)
// wrapBottom and wrapTop are PROG_ADDR_BITS wide (PioIsaPkg).
// Reset values are the RP2040 defaults (wrap 0..31, shift right, divide 1).
`default_nettype none

module PioConfigRegs
    import HostProtocolPkg::*, PioIsaPkg::PROG_ADDR_BITS;
(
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
            progCfg.wrapBottom <= 0;   progCfg.wrapTop <= 31;   progCfg.relativeJumps <= 1'b0;
            progCfg.sideSetCount <= 0; progCfg.sideSetOpt <= 1'b0;  progCfg.sideSetPindirs <= 1'b0;
            clkCfg.clkDivInt <= 1;   clkCfg.clkDivFrac <= 0;
            pinCfg.inBase <= 0;       pinCfg.outBase <= 0;     pinCfg.outCount <= 0;
            pinCfg.setBase <= 0;      pinCfg.setCount <= 0;    pinCfg.sideBase <= 0;   pinCfg.jmpPin <= 0;
            shiftCfg.inShiftRight <= 1'b1; shiftCfg.outShiftRight <= 1'b1;
            shiftCfg.autoPush <= 1'b0;     shiftCfg.autoPull <= 1'b0;
            shiftCfg.pushThresh <= 0;   shiftCfg.pullThresh <= 0;   shiftCfg.joinRx <= 1'b0;
            shiftCfg.statusSel <= 0;       shiftCfg.statusN <= 0;
            shiftCfg.crcReflected <= 1'b0;  shiftCfg.crcFeedIn <= 1'b0;  shiftCfg.crcFeedOut <= 1'b0;
            shiftCfg.crcPoly <= 0;         shiftCfg.crcInit <= 0;          shiftCfg.crcXorOut <= 0;        shiftCfg.crcResidue <= 0;
            pinCfg.pinsOutInit <= 0; pinCfg.pinsDirInit <= 0;  pinCfg.padOeInvert <= 0;
        end else if (cfgWr.wrEn) begin
            case (cfgReg_t'(cfgWr.addr))
                CFG_WRAP_BOTTOM:    progCfg.wrapBottom <= cfgWr.data[PROG_ADDR_BITS-1:0];
                CFG_WRAP_TOP:       progCfg.wrapTop    <= cfgWr.data[PROG_ADDR_BITS-1:0];
                CFG_SIDE_SET:       begin
                    progCfg.sideSetCount   <= cfgWr.data[2:0];
                    progCfg.sideSetOpt     <= cfgWr.data[3];
                    progCfg.sideSetPindirs <= cfgWr.data[4];
                    progCfg.relativeJumps  <= cfgWr.data[5];
                end
                CFG_CLKDIV_INT_LO:  clkCfg.clkDivInt[7:0]  <= cfgWr.data;
                CFG_CLKDIV_INT_HI:  clkCfg.clkDivInt[15:8] <= cfgWr.data;
                CFG_CLKDIV_FRAC:    clkCfg.clkDivFrac <= cfgWr.data;
                CFG_IN_BASE:        pinCfg.inBase     <= cfgWr.data[4:0];
                CFG_OUT_BASE:       pinCfg.outBase    <= cfgWr.data[4:0];
                CFG_OUT_COUNT:      pinCfg.outCount   <= cfgWr.data[5:0];
                CFG_SET_BASE:       pinCfg.setBase    <= cfgWr.data[4:0];
                CFG_SET_COUNT:      pinCfg.setCount   <= cfgWr.data[2:0];
                CFG_SIDE_BASE:      pinCfg.sideBase   <= cfgWr.data[4:0];
                CFG_JMP_PIN:        pinCfg.jmpPin     <= cfgWr.data[4:0];
                CFG_SHIFT_FLAGS:    begin
                    shiftCfg.inShiftRight  <= cfgWr.data[0];
                    shiftCfg.outShiftRight <= cfgWr.data[1];
                    shiftCfg.autoPush      <= cfgWr.data[2];
                    shiftCfg.autoPull      <= cfgWr.data[3];
                    shiftCfg.joinRx        <= cfgWr.data[4];
                end
                CFG_PUSH_THRESH:    shiftCfg.pushThresh <= cfgWr.data[4:0];
                CFG_PULL_THRESH:    shiftCfg.pullThresh <= cfgWr.data[4:0];
                CFG_PINS_OUT_INIT0: pinCfg.pinsOutInit[7:0]   <= cfgWr.data;
                CFG_PINS_OUT_INIT1: pinCfg.pinsOutInit[15:8]  <= cfgWr.data;
                CFG_PINS_OUT_INIT2: pinCfg.pinsOutInit[23:16] <= cfgWr.data;
                CFG_PINS_OUT_INIT3: pinCfg.pinsOutInit[31:24] <= cfgWr.data;
                CFG_PINS_DIR_INIT0: pinCfg.pinsDirInit[7:0]   <= cfgWr.data;
                CFG_PINS_DIR_INIT1: pinCfg.pinsDirInit[15:8]  <= cfgWr.data;
                CFG_PINS_DIR_INIT2: pinCfg.pinsDirInit[23:16] <= cfgWr.data;
                CFG_PINS_DIR_INIT3: pinCfg.pinsDirInit[31:24] <= cfgWr.data;
                CFG_STATUS:         begin
                    shiftCfg.statusSel <= {cfgWr.data[5], cfgWr.data[0]};
                    shiftCfg.statusN   <= cfgWr.data[4:1];
                end
                CFG_PAD_OE_INVERT:  pinCfg.padOeInvert <= cfgWr.data;
                CFG_CRC_CTL:        begin
                    shiftCfg.crcReflected <= cfgWr.data[5];
                    shiftCfg.crcFeedIn    <= cfgWr.data[6];
                    shiftCfg.crcFeedOut   <= cfgWr.data[7];
                end
                CFG_CRC_POLY0:      shiftCfg.crcPoly[7:0]      <= cfgWr.data;
                CFG_CRC_POLY1:      shiftCfg.crcPoly[15:8]     <= cfgWr.data;
                CFG_CRC_POLY2:      shiftCfg.crcPoly[23:16]    <= cfgWr.data;
                CFG_CRC_POLY3:      shiftCfg.crcPoly[31:24]    <= cfgWr.data;
                CFG_CRC_INIT0:      shiftCfg.crcInit[7:0]      <= cfgWr.data;
                CFG_CRC_INIT1:      shiftCfg.crcInit[15:8]     <= cfgWr.data;
                CFG_CRC_INIT2:      shiftCfg.crcInit[23:16]    <= cfgWr.data;
                CFG_CRC_INIT3:      shiftCfg.crcInit[31:24]    <= cfgWr.data;
                CFG_CRC_XOROUT0:    shiftCfg.crcXorOut[7:0]    <= cfgWr.data;
                CFG_CRC_XOROUT1:    shiftCfg.crcXorOut[15:8]   <= cfgWr.data;
                CFG_CRC_XOROUT2:    shiftCfg.crcXorOut[23:16]  <= cfgWr.data;
                CFG_CRC_XOROUT3:    shiftCfg.crcXorOut[31:24]  <= cfgWr.data;
                CFG_CRC_RESIDUE0:   shiftCfg.crcResidue[7:0]   <= cfgWr.data;
                CFG_CRC_RESIDUE1:   shiftCfg.crcResidue[15:8]  <= cfgWr.data;
                CFG_CRC_RESIDUE2:   shiftCfg.crcResidue[23:16] <= cfgWr.data;
                CFG_CRC_RESIDUE3:   shiftCfg.crcResidue[31:24] <= cfgWr.data;
                default: ;
            endcase
        end
    end
endmodule
