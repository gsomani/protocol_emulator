// Autopush into a full RX FIFO: the stalled IN must not keep shifting the ISR.
// The program is `in pins, 8 ; jmp 0` with autopush at 16 bits and pins held at
// 0xA5, so every pushed word is 0x0000A5A5. Nobody reads the RX FIFO until it is
// full and the engine has been stalled for a while; then the FIFO is drained slowly
// and every word, including the ones pushed after the stall, must still be
// 0x0000A5A5 (an engine that shifts while stalled pushes 0xA5A5A5A5).
`timescale 1ns/1ps
`default_nettype none

module PioAutopushStallTest (
    input  logic        clk,
    input  logic        rstN,
    output logic        done,
    output logic [31:0] errors
);
    `include "TbCheck.svh"

    logic [4:0]  addr;
    logic [15:0] instr;
    assign instr = (addr == 5'd0) ? 16'h4008 : 16'h0000;      // in pins, 8 ; jmp 0

    PioProgramCfgIf progCfg ();
    PioClockCfgIf   clkCfg ();
    PioPinCfgIf     pinCfg ();
    PioShiftCfgIf   shiftCfg ();
    initial begin
        progCfg.wrapBottom = 0;  progCfg.wrapTop = 1;
        progCfg.sideSetCount = 0;  progCfg.sideSetOpt = 0;  progCfg.sideSetPindirs = 0;
        clkCfg.clkDivInt = 1;  clkCfg.clkDivFrac = 0;
        pinCfg.inBase = 0;  pinCfg.outBase = 0;  pinCfg.outCount = 0;  pinCfg.setBase = 0;  pinCfg.setCount = 0;
        pinCfg.sideBase = 0;  pinCfg.jmpPin = 0;
        pinCfg.pinsOutInit = 0;  pinCfg.pinsDirInit = 0;  pinCfg.padOeInvert = 0;
        shiftCfg.inShiftRight = 0;  shiftCfg.outShiftRight = 1;  shiftCfg.autoPush = 1;  shiftCfg.autoPull = 0;
        shiftCfg.pushThresh = 16;  shiftCfg.pullThresh = 0;  shiftCfg.statusSel = 0;  shiftCfg.statusN = 0;
    end

    PioPinsIf pins ();
    TxPortIf  tx ();
    RxPortIf  rx ();
    assign pins.pinsIn = 32'h0000_00A5;
    initial begin tx.wrEn = 0;  tx.wrData = 0;  rx.rdEn = 0; end

    logic       en = 0;
    logic [7:0] irq;
    PioEngine #(.SM_ID(0), .FIFO_DEPTH(4)) eng (
        .clk(clk), .rstN(rstN), .enable(en), .instrAddr(addr), .instr(instr),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg),
        .pins(pins), .tx(tx), .rx(rx), .irqFlags(irq), .irqClear(8'd0));

    integer i;
    logic [31:0] word;
    initial begin
        done = 0;  errors = 0;
        wait (rstN === 1'b1);
        @(posedge clk);  en = 1;
        repeat (300) @(posedge clk);                  // FIFO full, engine stalled on the push
        check("rx full", rx.level, 4);

        // drain slowly: eight words, the last four pushed after the stall
        for (i = 0; i < 8; i = i + 1) begin
            @(posedge clk);
            word = rx.rdData;
            check("pushed word not empty", rx.empty, 0);
            check("pushed word", word, 32'h0000_A5A5);
            rx.rdEn = 1;  @(posedge clk);  rx.rdEn = 0;
            repeat (30) @(posedge clk);
        end
        done = 1;
    end
endmodule
