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
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioRomConfig #(.CLK_DIV_INT(16'd2), .OUT_COUNT(6'd1), .SET_COUNT(3'd1)) romCfg (
        .wrapBottom(feWb), .wrapTop(feWt), .sideSetCount(feSc), .sideSetOpt(feSo), .sideSetPindirs(feSp),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));
    PioPinsIf pins ();
    TxPortIf  tx ();
    RxPortIf  rx ();
    logic [7:0] feIrq;
    logic feEn = 0;
    assign pins.pinsIn = {31'd0, errLine};
    initial begin tx.wrEn = 0;  tx.wrData = 0;  rx.rdEn = 0; end
    PioEngine #(.SM_ID(1)) fe (
        .clk(clk), .rstN(rstN), .enable(feEn), .instrAddr(feAddr), .instr(feInstr),

        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins), .tx(tx), .rx(rx), .irqFlags(feIrq), .irqClear(8'd0));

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
        check("fe level after good", rx.level, 1);
        sendFrame(8'hA7, 0);
        check("fe level after bad", rx.level, 1);
        check("fe irq flag 5", {24'd0, feIrq}, 32'h20);
        sendFrame(8'h96, 1);
        check("fe level after 2nd good", rx.level, 2);
        done = 1;
    end
endmodule
