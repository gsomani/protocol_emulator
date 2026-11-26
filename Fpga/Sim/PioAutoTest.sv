// Autopush at threshold 16 and autopull across two TX words (TestAuto.pio).
`timescale 1ns/1ps
`default_nettype none

module PioAutoTest (
    input  logic        clk,
    input  logic        rstN,
    output logic        done,
    output logic [31:0] errors
);
    `include "TbCheck.svh"

    logic [4:0] auAddr; logic [15:0] auInstr;
    logic [4:0] auWb, auWt; logic [2:0] auSc; logic auSo, auSp;
    TestAutoRom auRom(.addr(auAddr), .instr(auInstr), .wrapBottom(auWb), .wrapTop(auWt),
                      .sideSetCount(auSc), .sideSetOpt(auSo), .sideSetPindirs(auSp));
    logic [31:0] auOut, auDir, auRxData; logic auRxEmpty;
    logic auEn = 0, auTxWr = 0; logic [31:0] auTxData = 0; logic auRxRd = 0;
    logic auTxFull; logic [3:0] auTxLvl, auRxLvl; logic [7:0] auIrq;
    PioEngine #(.SM_ID(0)) au (
        .clk(clk), .rstN(rstN), .enable(auEn), .clkDivInt(16'd1), .clkDivFrac(8'd0),
        .instrAddr(auAddr), .instr(auInstr), .wrapBottom(auWb), .wrapTop(auWt),
        .sideSetCount(auSc), .sideSetOpt(auSo), .sideSetPindirs(auSp),
        .inBase(5'd0), .outBase(5'd0), .outCount(6'd1), .setBase(5'd0), .setCount(3'd1),
        .sideBase(5'd0), .jmpPin(5'd0),
        .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b1), .autoPull(1'b1),
        .pushThresh(5'd16), .pullThresh(5'd16), .statusSel(1'b0), .statusN(4'd0),
        .pinsIn(32'd0), .pinsOutInit(32'd0), .pinsDirInit(32'd0), .pinsOut(auOut), .pinsDir(auDir),
        .txWrEn(auTxWr), .txWrData(auTxData), .txFull(auTxFull), .txLevel(auTxLvl),
        .rxRdEn(auRxRd), .rxRdData(auRxData), .rxEmpty(auRxEmpty), .rxLevel(auRxLvl),
        .irqFlags(auIrq), .irqClear(8'd0));

    logic [31:0] auWords [0:7];
    integer auCount = 0;
    always @(posedge clk) begin
        auRxRd <= 0;
        if (!auRxEmpty && !auRxRd) begin
            auWords[auCount] <= auRxData; auCount <= auCount + 1; auRxRd <= 1;
        end
    end

    initial begin
        done = 0;  errors = 0;
        wait (rstN === 1'b1);
        auEn = 1;
        @(posedge clk);
        @(posedge clk);
        @(posedge clk); auTxWr <= 1; auTxData <= 32'hCAFEBABE;
        @(posedge clk); auTxData <= 32'h11223344;
        @(posedge clk); auTxWr <= 0;
        repeat (300) @(posedge clk);

        check("auto count", auCount, 4);
        check("auto R0", auWords[0], 32'h1A1A0000);
        check("auto R1", auWords[1], 32'h000000BE);
        check("auto R2", auWords[2], 32'h000000BA);
        check("auto R3", auWords[3], 32'h00000044);
        done = 1;
    end
endmodule
