// The design under test of the UART loopback test (PioEngineTb.cpp, function runUartLoop), with
// plain ports: UartTx -> UartRx on two engine pairs, pair 0 at divider 1.0, pair 1 at
// 29 + 76/256 (115200 baud at 27 MHz). The testbench feeds the transmitters, drains the
// receivers and looks at the transmit line of each pair (lineW).
`timescale 1ns/1ps
`default_nettype none

module PioEngineUartLoopDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic [1:0]  en,
    input  logic [7:0]  txByte0,
    input  logic [7:0]  txByte1,
    input  logic [1:0]  txWr,
    output logic [1:0]  txFull,
    output logic [1:0]  rxEmpty,
    input  logic [1:0]  rxRd,
    output logic [31:0] rxWord0,
    output logic [31:0] rxWord1,
    output logic [1:0]  line,
    output logic [7:0]  rxIrq0,
    output logic [7:0]  rxIrq1
);
    genvar g;
    logic [1:0]  uartEn;
    logic [7:0]  txByteReg [0:1];
    logic [1:0]  txFullW;
    logic [1:0]  rxEmptyW;
    logic [1:0]  rxRdW;
    logic [31:0] rxWord [0:1];
    logic [1:0]  lineW;
    logic [7:0]  rxIrq [0:1];

    assign uartEn       = en;
    assign txByteReg[0] = txByte0;
    assign txByteReg[1] = txByte1;
    assign rxRdW        = rxRd;
    assign txFull       = txFullW;
    assign rxEmpty      = rxEmptyW;
    assign rxWord0      = rxWord[0];
    assign rxWord1      = rxWord[1];
    assign line         = lineW;
    assign rxIrq0       = rxIrq[0];
    assign rxIrq1       = rxIrq[1];

    generate
        for (g = 0; g < 2; g = g + 1) begin : pair
            logic [PioIsaPkg::PROG_ADDR_BITS-1:0] txAddr, rxAddr; logic [15:0] txInstr, rxInstr;
            logic [PioIsaPkg::PROG_ADDR_BITS-1:0] txWb, txWt, rxWb, rxWt; logic [2:0] txSc, rxSc;
            logic txSo, txSp, rxSo, rxSp;
            UartTxRom txRom(.addr(txAddr), .instr(txInstr), .wrapBottom(txWb), .wrapTop(txWt),
                            .sideSetCount(txSc), .sideSetOpt(txSo), .sideSetPindirs(txSp));
            UartRxRom rxRom(.addr(rxAddr), .instr(rxInstr), .wrapBottom(rxWb), .wrapTop(rxWt),
                            .sideSetCount(rxSc), .sideSetOpt(rxSo), .sideSetPindirs(rxSp));
            logic [7:0]  txIrq;
            localparam [7:0] FRAC = (g == 0) ? 0 : 76;
            localparam [15:0] INTD = (g == 0) ? 1 : 29;

            // transmitter: output idles high, fed from txWr/txByteReg
            PioProgramCfgIf txProgCfg ();
            PioClockCfgIf txClkCfg ();
            PioPinCfgIf txPinCfg ();
            PioShiftCfgIf txShiftCfg ();
            PioRomConfig #(.CLK_DIV_INT(INTD), .CLK_DIV_FRAC(FRAC), .OUT_COUNT(1), .SET_COUNT(1),
                           .PINS_OUT_INIT(1), .PINS_DIR_INIT(1)) txCfgGen (
                .wrapBottom(txWb), .wrapTop(txWt), .sideSetCount(txSc), .sideSetOpt(txSo), .sideSetPindirs(txSp),
                .progCfg(txProgCfg), .clkCfg(txClkCfg), .pinCfg(txPinCfg), .shiftCfg(txShiftCfg));
            PioPinsIf txPins ();
            TxPortIf  txFifoIn ();
            RxPortIf  txFifoOut ();
            assign txPins.pinsIn    = 0;
            assign txFifoIn.wrEn    = txWr[g];
            assign txFifoIn.wrData  = {24'(0), txByteReg[g]};
            assign txFullW[g]       = txFifoIn.full;
            assign txFifoOut.rdEn   = 1'b0;
            PioEngine #(.SM_ID(0)) tx (
                .clk(clk), .rstN(rstN), .enable(uartEn[g]), .instrAddr(txAddr), .instr(txInstr),
                .progCfg(txProgCfg), .clkCfg(txClkCfg), .pinCfg(txPinCfg), .shiftCfg(txShiftCfg), .pins(txPins), .tx(txFifoIn), .rx(txFifoOut), .irqFlags(txIrq), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());
            assign lineW[g] = txPins.pinsOut[0];

            // receiver: reads the transmitter's output level
            PioProgramCfgIf rxProgCfg ();
            PioClockCfgIf rxClkCfg ();
            PioPinCfgIf rxPinCfg ();
            PioShiftCfgIf rxShiftCfg ();
            PioRomConfig #(.CLK_DIV_INT(INTD), .CLK_DIV_FRAC(FRAC), .OUT_COUNT(1), .SET_COUNT(1)) rxCfgGen (
                .wrapBottom(rxWb), .wrapTop(rxWt), .sideSetCount(rxSc), .sideSetOpt(rxSo), .sideSetPindirs(rxSp),
                .progCfg(rxProgCfg), .clkCfg(rxClkCfg), .pinCfg(rxPinCfg), .shiftCfg(rxShiftCfg));
            PioPinsIf rxPins ();
            TxPortIf  rxFifoIn ();
            RxPortIf  rxFifoOut ();
            assign rxPins.pinsIn    = {31'(0), txPins.pinsOut[0]};
            assign rxFifoIn.wrEn    = 1'b0;
            assign rxFifoIn.wrData  = 0;
            assign rxFifoOut.rdEn   = rxRdW[g];
            assign rxWord[g]        = rxFifoOut.rdData;
            assign rxEmptyW[g]      = rxFifoOut.empty;
            PioEngine #(.SM_ID(0)) rx (
                .clk(clk), .rstN(rstN), .enable(uartEn[g]), .instrAddr(rxAddr), .instr(rxInstr),
                .progCfg(rxProgCfg), .clkCfg(rxClkCfg), .pinCfg(rxPinCfg), .shiftCfg(rxShiftCfg), .pins(rxPins), .tx(rxFifoIn), .rx(rxFifoOut), .irqFlags(rxIrq[g]), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr());
        end
    endgenerate
endmodule
