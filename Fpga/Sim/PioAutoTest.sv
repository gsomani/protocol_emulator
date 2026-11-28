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
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioRomConfig #(.OUT_COUNT(6'd1), .SET_COUNT(3'd1), .AUTO_PUSH(1'b1), .AUTO_PULL(1'b1),
                   .PUSH_THRESH(5'd16), .PULL_THRESH(5'd16)) romCfg (
        .wrapBottom(auWb), .wrapTop(auWt), .sideSetCount(auSc), .sideSetOpt(auSo), .sideSetPindirs(auSp),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
    PioPinsIf pins ();
    TxPortIf  tx ();
    RxPortIf  rx ();
    logic auEn = 0;
    logic [7:0] auIrq;
    assign pins.pinsIn = 32'd0;
    initial begin tx.wrEn = 0;  tx.wrData = 0;  rx.rdEn = 0; end
    PioEngine #(.SM_ID(0)) au (
        .clk(clk), .rstN(rstN), .enable(auEn), .instrAddr(auAddr), .instr(auInstr),

        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx), .irqFlags(auIrq), .irqClear(8'd0));

    logic [31:0] auWords [0:7];
    integer auCount = 0;
    always @(posedge clk) begin
        rx.rdEn <= 0;
        if (!rx.empty && !rx.rdEn) begin
            auWords[auCount] <= rx.rdData; auCount <= auCount + 1; rx.rdEn <= 1;
        end
    end

    initial begin
        done = 0;  errors = 0;
        wait (rstN === 1'b1);
        auEn = 1;
        @(posedge clk);
        @(posedge clk);
        @(posedge clk); tx.wrEn <= 1; tx.wrData <= 32'hCAFEBABE;
        @(posedge clk); tx.wrData <= 32'h11223344;
        @(posedge clk); tx.wrEn <= 0;
        repeat (300) @(posedge clk);

        check("auto count", auCount, 4);
        check("auto R0", auWords[0], 32'h1A1A0000);
        check("auto R1", auWords[1], 32'h000000BE);
        check("auto R2", auWords[2], 32'h000000BA);
        check("auto R3", auWords[3], 32'h00000044);
        done = 1;
    end
endmodule
