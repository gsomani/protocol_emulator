// UartRx framing error: a good byte, a byte with a low stop bit (dropped, IRQ
// flag 4 + SM_ID raised), then another good byte.
`timescale 1ns/1ps
`default_nettype none

module PioFrameErrTest (
    input  logic        clk,
    input  logic        rstN,
    output logic        done,
    output logic [31:0] errors
);
    `include "TbCheck.svh"

    logic errLine = 1;
    logic [4:0] feAddr; logic [15:0] feInstr;
    logic [4:0] feWb, feWt; logic [2:0] feSc; logic feSo, feSp;
    UartRxRom feRom(.addr(feAddr), .instr(feInstr), .wrapBottom(feWb), .wrapTop(feWt),
                    .sideSetCount(feSc), .sideSetOpt(feSo), .sideSetPindirs(feSp));
    logic [31:0] feOut, feDir, feRxData; logic feRxEmpty, feTxFull; logic [3:0] feTxLvl, feRxLvl; logic [7:0] feIrq;
    logic feEn = 0;
    PioEngine #(.SM_ID(1)) fe (
        .clk(clk), .rstN(rstN), .enable(feEn), .clkDivInt(16'd2), .clkDivFrac(8'd0),
        .instrAddr(feAddr), .instr(feInstr), .wrapBottom(feWb), .wrapTop(feWt),
        .sideSetCount(feSc), .sideSetOpt(feSo), .sideSetPindirs(feSp),
        .inBase(5'd0), .outBase(5'd0), .outCount(6'd1), .setBase(5'd0), .setCount(3'd1),
        .sideBase(5'd0), .jmpPin(5'd0),
        .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b0), .autoPull(1'b0),
        .pushThresh(5'd0), .pullThresh(5'd0), .statusSel(1'b0), .statusN(4'd0),
        .pinsIn({31'd0, errLine}), .pinsOutInit(32'd0), .pinsDirInit(32'd0),
        .pinsOut(feOut), .pinsDir(feDir),
        .txWrEn(1'b0), .txWrData(32'd0), .txFull(feTxFull), .txLevel(feTxLvl),
        .rxRdEn(1'b0), .rxRdData(feRxData), .rxEmpty(feRxEmpty), .rxLevel(feRxLvl),
        .irqFlags(feIrq), .irqClear(8'd0));

    // one UART frame on errLine at 16 clk per bit (divider 2 * 8 cycles/bit)
    task sendFrame(input logic [7:0] b, input goodStop);
        integer k;
        begin
            errLine = 0; repeat (16) @(posedge clk);
            for (k = 0; k < 8; k = k + 1) begin errLine = b[k]; repeat (16) @(posedge clk); end
            errLine = goodStop; repeat (16) @(posedge clk);
            errLine = 1; repeat (32) @(posedge clk);
        end
    endtask

    initial begin
        done = 0;  errors = 0;
        wait (rstN === 1'b1);
        feEn = 1; repeat (4) @(posedge clk);
        sendFrame(8'h3C, 1);
        check("fe level after good", feRxLvl, 1);
        sendFrame(8'hA7, 0);
        check("fe level after bad", feRxLvl, 1);
        check("fe irq flag 5", {24'd0, feIrq}, 32'h20);
        sendFrame(8'h96, 1);
        check("fe level after 2nd good", feRxLvl, 2);
        done = 1;
    end
endmodule
