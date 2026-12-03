// The design under test of the ISA sweep (PioEngineTb.cpp, function runIsa), with plain ports:
// TestIsaA and TestIsaB on two engines. The testbench enables the engines, writes the TX FIFO
// of engine 1, drains both RX FIFOs and reads the final pin levels, directions and IRQ flags.
`timescale 1ns/1ps
`default_nettype none

module PioEngineIsaDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic [1:0]  en,
    input  logic [1:0]  txWr,
    input  logic [31:0] txData0,
    input  logic [31:0] txData1,
    input  logic [1:0]  rxRd,
    output logic [1:0]  rxEmpty,
    output logic [31:0] rxData0,
    output logic [31:0] rxData1,
    output logic [31:0] out0,
    output logic [31:0] out1,
    output logic [31:0] dir0,
    output logic [31:0] dir1,
    output logic [7:0]  irq0,
    output logic [7:0]  irq1
);
    genvar g;
    logic [1:0]  isaEn;
    logic [1:0]  isaTxWr;
    logic [31:0] isaTxData [0:1];
    logic [1:0]  isaRxEmpty;
    logic [1:0]  isaRxRd;
    logic [31:0] isaRxData [0:1];
    logic [31:0] isaOut [0:1];
    logic [31:0] isaDir [0:1];
    logic [7:0]  isaIrq [0:1];
    logic [1:0]  isaTxFull;

    assign isaEn        = en;
    assign isaTxWr      = txWr;
    assign isaTxData[0] = txData0;
    assign isaTxData[1] = txData1;
    assign isaRxRd      = rxRd;
    assign rxEmpty      = isaRxEmpty;
    assign rxData0      = isaRxData[0];
    assign rxData1      = isaRxData[1];
    assign out0         = isaOut[0];
    assign out1         = isaOut[1];
    assign dir0         = isaDir[0];
    assign dir1         = isaDir[1];
    assign irq0         = isaIrq[0];
    assign irq1         = isaIrq[1];

    generate
        for (g = 0; g < 2; g = g + 1) begin : isaSet
            logic [PioIsaPkg::PROG_ADDR_BITS-1:0] addr; logic [15:0] instr;
            logic [PioIsaPkg::PROG_ADDR_BITS-1:0] wb, wt; logic [2:0] sc; logic so, sp;
            if (g == 0) begin : romA
                TestIsaARom rom(.addr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp));
            end else begin : romB
                TestIsaBRom rom(.addr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp));
            end
            PioProgramCfgIf progCfg ();
            PioClockCfgIf clkCfg ();
            PioPinCfgIf pinCfg ();
            PioShiftCfgIf shiftCfg ();
            PioRomConfig #(.OUT_COUNT(8), .SET_COUNT(5), .SIDE_BASE(8)) romCfg (
                .wrapBottom(wb), .wrapTop(wt), .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp),
                .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
            PioPinsIf pins ();
            TxPortIf  tx ();
            RxPortIf  rx ();
            assign pins.pinsIn = 32'h0000_00A5;
            assign isaOut[g]   = pins.pinsOut;
            assign isaDir[g]   = pins.pinsDir;
            assign tx.wrEn     = isaTxWr[g];
            assign tx.wrData   = isaTxData[g];
            assign isaTxFull[g] = tx.full;
            assign rx.rdEn     = isaRxRd[g];
            assign isaRxData[g] = rx.rdData;
            assign isaRxEmpty[g] = rx.empty;
            PioEngine #(.SM_ID(0)) eng (
                .clk(clk), .rstN(rstN), .enable(isaEn[g]), .instrAddr(addr), .instr(instr),
                .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx), .irqFlags(isaIrq[g]), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());
        end
    endgenerate
endmodule
