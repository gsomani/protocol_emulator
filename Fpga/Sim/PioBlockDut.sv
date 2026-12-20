// N_BLOCKS independent PioBlocks (program RAM + engine) on one clock and reset, with plain ports: the top level of the
// C++ testbench PioEngineTb.cpp. Every port of a block is an array indexed by the block: its program write port, all
// its settings (the members of PioProgramCfgIf, PioClockCfgIf, PioPinCfgIf and PioShiftCfgIf, under the same names),
// its pins, both FIFOs and its IRQ flags. The testbench writes the programs (PioBlockBench.h), sets the settings and
// connects blocks to each other and to the device models. The blocks share nothing in here: a test that has two
// engines share their IRQ flags or one engine read another's pin wires that in C++.
// SM_IDS and FIFO_LOG2 set the SM_ID and the FIFO depth of each block (RX_FIFO_LOG2 the RX FIFO's, FIFO_LOG2's by default);
// smIds gives SM_IDS back so that the testbench can
// check it was built with the layout it expects.
`timescale 1ns/1ps
`default_nettype none

module PioBlockDut #(
    parameter int             N_BLOCKS  = 1,                 // at most 32
    parameter logic [63:0]    SM_IDS    = '0,                // 2 bits per block: block i has SM_ID SM_IDS[2i+1:2i]
    parameter logic [127:0]   FIFO_LOG2 = {32{4'd2}},        // 4 bits per block: FIFO depth 2**FIFO_LOG2[4i+3:4i] (4)
    parameter logic [127:0]   RX_FIFO_LOG2 = FIFO_LOG2       // the same for the RX FIFO
) (
    input  logic        clk,
    input  logic        rstN,
    output logic [63:0] smIds,
    input  logic        enable          [N_BLOCKS],
    // program write port
    input  logic        progWrEn        [N_BLOCKS],
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0] progAddr [N_BLOCKS],
    input  logic [15:0] progData        [N_BLOCKS],
    // PioProgramCfgIf
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wrapBottom [N_BLOCKS],
    input  logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wrapTop    [N_BLOCKS],
    input  logic [2:0]  sideSetCount    [N_BLOCKS],
    input  logic        sideSetOpt      [N_BLOCKS],
    input  logic        sideSetPindirs  [N_BLOCKS],
    input  logic        relativeJumps   [N_BLOCKS],
    // PioClockCfgIf
    input  logic [15:0] clkDivInt       [N_BLOCKS],
    input  logic [7:0]  clkDivFrac      [N_BLOCKS],
    // PioPinCfgIf
    input  logic [4:0]  inBase          [N_BLOCKS],
    input  logic [4:0]  outBase         [N_BLOCKS],
    input  logic [5:0]  outCount        [N_BLOCKS],
    input  logic [4:0]  setBase         [N_BLOCKS],
    input  logic [2:0]  setCount        [N_BLOCKS],
    input  logic [4:0]  sideBase        [N_BLOCKS],
    input  logic [4:0]  jmpPin          [N_BLOCKS],
    input  logic [31:0] pinsOutInit     [N_BLOCKS],
    input  logic [31:0] pinsDirInit     [N_BLOCKS],
    input  logic [7:0]  padOeInvert     [N_BLOCKS],
    // PioShiftCfgIf
    input  logic        inShiftRight    [N_BLOCKS],
    input  logic        outShiftRight   [N_BLOCKS],
    input  logic        autoPush        [N_BLOCKS],
    input  logic        autoPull        [N_BLOCKS],
    input  logic [4:0]  pushThresh      [N_BLOCKS],
    input  logic [4:0]  pullThresh      [N_BLOCKS],
    input  logic        joinRx          [N_BLOCKS],
    input  logic [1:0]  statusSel       [N_BLOCKS],
    input  logic [3:0]  statusN         [N_BLOCKS],
    input  logic        crcReflected    [N_BLOCKS],
    input  logic        crcFeedIn       [N_BLOCKS],
    input  logic        crcFeedOut      [N_BLOCKS],
    input  logic [31:0] crcPoly         [N_BLOCKS],
    input  logic [31:0] crcInit         [N_BLOCKS],
    input  logic [31:0] crcXorOut       [N_BLOCKS],
    input  logic [31:0] crcResidue      [N_BLOCKS],
    // pins
    input  logic [31:0] pinsIn          [N_BLOCKS],
    output logic [31:0] pinsOut         [N_BLOCKS],
    output logic [31:0] pinsDir         [N_BLOCKS],
    // FIFOs
    input  logic        txWrEn          [N_BLOCKS],
    input  logic [31:0] txWrData        [N_BLOCKS],
    output logic        txFull          [N_BLOCKS],
    output logic [9:0]  txLevel         [N_BLOCKS],
    input  logic        rxRdEn          [N_BLOCKS],
    output logic [31:0] rxData          [N_BLOCKS],
    output logic        rxEmpty         [N_BLOCKS],
    output logic [9:0]  rxLevel         [N_BLOCKS],
    // IRQ flags
    output logic [7:0]  irqFlags        [N_BLOCKS],
    input  logic [7:0]  irqClear        [N_BLOCKS],
    input  logic [7:0]  irqExtSet       [N_BLOCKS],
    input  logic [7:0]  irqExtClr       [N_BLOCKS],
    output logic [7:0]  irqSet          [N_BLOCKS],
    output logic [7:0]  irqClr          [N_BLOCKS]
);
    assign smIds = SM_IDS;

    genvar i;
    generate
        for (i = 0; i < N_BLOCKS; i = i + 1) begin : slot
            WritePortIf #(.ADDR_W(PioIsaPkg::PROG_ADDR_BITS), .DATA_W(16)) prog ();
            PioProgramCfgIf progCfg ();
            PioClockCfgIf   clkCfg ();
            PioPinCfgIf     pinCfg ();
            PioShiftCfgIf   shiftCfg ();
            PioPinsIf       pins ();
            TxPortIf        tx ();
            RxPortIf        rx ();

            assign prog.wrEn = progWrEn[i];  assign prog.addr = progAddr[i];  assign prog.data = progData[i];

            assign progCfg.wrapBottom     = wrapBottom[i];
            assign progCfg.wrapTop        = wrapTop[i];
            assign progCfg.sideSetCount   = sideSetCount[i];
            assign progCfg.sideSetOpt     = sideSetOpt[i];
            assign progCfg.sideSetPindirs = sideSetPindirs[i];
            assign progCfg.relativeJumps  = relativeJumps[i];

            assign clkCfg.clkDivInt  = clkDivInt[i];
            assign clkCfg.clkDivFrac = clkDivFrac[i];

            assign pinCfg.inBase      = inBase[i];
            assign pinCfg.outBase     = outBase[i];
            assign pinCfg.outCount    = outCount[i];
            assign pinCfg.setBase     = setBase[i];
            assign pinCfg.setCount    = setCount[i];
            assign pinCfg.sideBase    = sideBase[i];
            assign pinCfg.jmpPin      = jmpPin[i];
            assign pinCfg.pinsOutInit = pinsOutInit[i];
            assign pinCfg.pinsDirInit = pinsDirInit[i];
            assign pinCfg.padOeInvert = padOeInvert[i];

            assign shiftCfg.inShiftRight  = inShiftRight[i];
            assign shiftCfg.outShiftRight = outShiftRight[i];
            assign shiftCfg.autoPush      = autoPush[i];
            assign shiftCfg.autoPull      = autoPull[i];
            assign shiftCfg.pushThresh    = pushThresh[i];
            assign shiftCfg.pullThresh    = pullThresh[i];
            assign shiftCfg.joinRx        = joinRx[i];
            assign shiftCfg.statusSel     = statusSel[i];
            assign shiftCfg.statusN       = statusN[i];
            assign shiftCfg.crcReflected  = crcReflected[i];
            assign shiftCfg.crcFeedIn     = crcFeedIn[i];
            assign shiftCfg.crcFeedOut    = crcFeedOut[i];
            assign shiftCfg.crcPoly       = crcPoly[i];
            assign shiftCfg.crcInit       = crcInit[i];
            assign shiftCfg.crcXorOut     = crcXorOut[i];
            assign shiftCfg.crcResidue    = crcResidue[i];

            assign pins.pinsIn = pinsIn[i];
            assign pinsOut[i]  = pins.pinsOut;
            assign pinsDir[i]  = pins.pinsDir;

            assign tx.wrEn     = txWrEn[i];
            assign tx.commit   = 1'b0;            // the TX FIFO is not staged here
            assign tx.drop     = 1'b0;
            assign tx.wrData   = txWrData[i];
            assign txFull[i]   = tx.full;
            assign txLevel[i]  = tx.level;
            assign rx.rdEn     = rxRdEn[i];
            assign rxData[i]   = rx.rdData;
            assign rxEmpty[i]  = rx.empty;
            assign rxLevel[i]  = rx.level;

            PioBlock #(.SM_ID(int'(SM_IDS[2*i +: 2])), .FIFO_DEPTH(1 << FIFO_LOG2[4*i +: 4]),
                       .RX_FIFO_DEPTH(1 << RX_FIFO_LOG2[4*i +: 4])) block (
                .clk(clk), .rstN(rstN), .enable(enable[i]), .prog(prog),
                .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx),
                .irqFlags(irqFlags[i]), .irqClear(irqClear[i]), .irqExtSet(irqExtSet[i]), .irqExtClr(irqExtClr[i]),
                .irqSet(irqSet[i]), .irqClr(irqClr[i]));
        end
    endgenerate
endmodule
