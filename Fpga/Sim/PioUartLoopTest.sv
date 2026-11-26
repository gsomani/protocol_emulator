// UartTx -> UartRx loopback on two engine pairs: pair 0 at divider 1.0, pair 1
// at 29 + 76/256 (115200 baud at 27 MHz). Also checks the TX waveform directly.
`timescale 1ns/1ps
`default_nettype none

module PioUartLoopTest (
    input  logic        clk,
    input  logic        rstN,
    output logic        done,
    output logic [31:0] errors
);
    `include "TbCheck.svh"

    genvar g;
    logic [1:0]  uartEn = 2'b00;
    logic [7:0]  txByteReg [0:1];
    logic [1:0]  txWr = 0;
    logic [1:0]  txFullW;
    logic [1:0]  rxEmptyW;
    logic [1:0]  rxRd = 0;
    logic [31:0] rxWord [0:1];
    logic [1:0]  lineW;
    logic [7:0]  rxIrq [0:1];

    generate
        for (g = 0; g < 2; g = g + 1) begin : pair
            logic [4:0] txAddr, rxAddr; logic [15:0] txInstr, rxInstr;
            logic [4:0] txWb, txWt, rxWb, rxWt; logic [2:0] txSc, rxSc;
            logic txSo, txSp, rxSo, rxSp;
            UartTxRom txRom(.addr(txAddr), .instr(txInstr), .wrapBottom(txWb), .wrapTop(txWt),
                            .sideSetCount(txSc), .sideSetOpt(txSo), .sideSetPindirs(txSp));
            UartRxRom rxRom(.addr(rxAddr), .instr(rxInstr), .wrapBottom(rxWb), .wrapTop(rxWt),
                            .sideSetCount(rxSc), .sideSetOpt(rxSo), .sideSetPindirs(rxSp));
            logic [31:0] txPins, txDirs, rxPinsOut, rxDirs;
            logic [3:0]  txLvl, rxLvl, rxTxLvl;
            logic [7:0]  txIrq;
            logic [31:0] unusedTxRx; logic unusedTxEmpty; logic rxTxFull;
            localparam [7:0] FRAC = (g == 0) ? 8'd0 : 8'd76;
            localparam [15:0] INTD = (g == 0) ? 16'd1 : 16'd29;
            PioEngine #(.SM_ID(0)) tx (
                .clk(clk), .rstN(rstN), .enable(uartEn[g]), .clkDivInt(INTD), .clkDivFrac(FRAC),
                .instrAddr(txAddr), .instr(txInstr), .wrapBottom(txWb), .wrapTop(txWt),
                .sideSetCount(txSc), .sideSetOpt(txSo), .sideSetPindirs(txSp),
                .inBase(5'd0), .outBase(5'd0), .outCount(6'd1), .setBase(5'd0), .setCount(3'd1),
                .sideBase(5'd0), .jmpPin(5'd0),
                .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b0), .autoPull(1'b0),
                .pushThresh(5'd0), .pullThresh(5'd0), .statusSel(1'b0), .statusN(4'd0),
                .pinsIn(32'd0), .pinsOutInit(32'd1), .pinsDirInit(32'd1),
                .pinsOut(txPins), .pinsDir(txDirs),
                .txWrEn(txWr[g]), .txWrData({24'd0, txByteReg[g]}), .txFull(txFullW[g]), .txLevel(txLvl),
                .rxRdEn(1'b0), .rxRdData(unusedTxRx), .rxEmpty(unusedTxEmpty), .rxLevel(),
                .irqFlags(txIrq), .irqClear(8'd0));
            assign lineW[g] = txPins[0];
            PioEngine #(.SM_ID(0)) rx (
                .clk(clk), .rstN(rstN), .enable(uartEn[g]), .clkDivInt(INTD), .clkDivFrac(FRAC),
                .instrAddr(rxAddr), .instr(rxInstr), .wrapBottom(rxWb), .wrapTop(rxWt),
                .sideSetCount(rxSc), .sideSetOpt(rxSo), .sideSetPindirs(rxSp),
                .inBase(5'd0), .outBase(5'd0), .outCount(6'd1), .setBase(5'd0), .setCount(3'd1),
                .sideBase(5'd0), .jmpPin(5'd0),
                .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b0), .autoPull(1'b0),
                .pushThresh(5'd0), .pullThresh(5'd0), .statusSel(1'b0), .statusN(4'd0),
                .pinsIn({31'd0, txPins[0]}), .pinsOutInit(32'd0), .pinsDirInit(32'd0),
                .pinsOut(rxPinsOut), .pinsDir(rxDirs),
                .txWrEn(1'b0), .txWrData(32'd0), .txFull(rxTxFull), .txLevel(rxTxLvl),
                .rxRdEn(rxRd[g]), .rxRdData(rxWord[g]), .rxEmpty(rxEmptyW[g]), .rxLevel(rxLvl),
                .irqFlags(rxIrq[g]), .irqClear(8'd0));
        end
    endgenerate

    // Send a string through each pair; collect what the receivers see.
    logic [7:0] msg [0:5];
    integer sentA = 0, sentB = 0, gotA = 0, gotB = 0;
    logic [7:0] recvA [0:7]; logic [7:0] recvB [0:7];
    always @(posedge clk) begin
        txWr <= 2'b00;
        if (uartEn[0] && !txFullW[0] && sentA < 6 && !txWr[0]) begin txByteReg[0] <= msg[sentA]; txWr[0] <= 1; sentA <= sentA + 1; end
        if (uartEn[1] && !txFullW[1] && sentB < 6 && !txWr[1]) begin txByteReg[1] <= msg[sentB]; txWr[1] <= 1; sentB <= sentB + 1; end
        rxRd <= 2'b00;
        if (!rxEmptyW[0] && !rxRd[0]) begin recvA[gotA] <= rxWord[0][31:24]; gotA <= gotA + 1; rxRd[0] <= 1; end
        if (!rxEmptyW[1] && !rxRd[1]) begin recvB[gotB] <= rxWord[1][31:24]; gotB <= gotB + 1; rxRd[1] <= 1; end
    end

    // Independent check of the TX waveform on pair 0 (8 clk per bit): the first
    // frame must be 'H' = 0x48, LSB first, start low, stop high. This does not
    // rely on the RX engine, so a timing bug common to both cannot hide.
    integer wk;
    logic [7:0] wfByte;
    initial begin
        wait (uartEn[0] === 1'b1);
        @(negedge lineW[0]);
        @(posedge clk);                       // edge seen at a clock boundary
        repeat (3) @(posedge clk);            // middle of the start bit
        check("tx start bit", lineW[0], 0);
        for (wk = 0; wk < 8; wk = wk + 1) begin
            repeat (8) @(posedge clk);
            wfByte[wk] = lineW[0];
        end
        check("tx frame byte", wfByte, 8'h48);
        repeat (8) @(posedge clk);
        check("tx stop bit", lineW[0], 1);
    end

    integer n;
    initial begin
        done = 0;  errors = 0;
        msg[0]="H"; msg[1]="e"; msg[2]="l"; msg[3]="l"; msg[4]="o"; msg[5]=8'h55;
        wait (rstN === 1'b1);
        uartEn = 2'b11;
        repeat (20000) @(posedge clk);

        check("uartA count", gotA, 6);
        check("uartB count", gotB, 6);
        for (n = 0; n < 6; n = n + 1) begin
            check("uartA byte", recvA[n], msg[n]);
            check("uartB byte", recvB[n], msg[n]);
        end
        check("uart irq A", {24'd0, rxIrq[0]}, 0);
        check("uart irq B", {24'd0, rxIrq[1]}, 0);
        done = 1;
    end
endmodule
