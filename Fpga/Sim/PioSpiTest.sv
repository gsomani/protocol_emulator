// SPI master on the generic PioBlock. The assembled SpiCpha0 / SpiCpha1 programs
// (read from their generated ROM modules) are written into the block's program
// RAM through the write port, then run against a behavioural slave. The same
// block is reloaded and reconfigured for each run, so this also checks that no
// protocol is built into PioBlock.
//
// Pins: MOSI = 0 (OUT), SCK = 1 (side-set), MISO = 2 (IN). Chip select is a
// testbench signal. Frames are 8 bits, MSB first, four bytes per run.
`timescale 1ns/1ps
`default_nettype none

module PioSpiTest (
    input  logic        clk,
    input  logic        rstN,
    output logic        done,
    output logic [31:0] errors
);
    `include "TbCheck.svh"

    // ---------------------------------------------------------------- program sources
    logic [4:0]  romAddr = 0;
    logic [15:0] instr0, instr1;
    logic [4:0]  wrapB0, wrapT0, wrapB1, wrapT1;
    logic [2:0]  sideCount0, sideCount1;
    logic        sideOpt0, sideOpt1, sidePin0, sidePin1;
    SpiCpha0Rom rom0 (.addr(romAddr), .instr(instr0), .wrapBottom(wrapB0), .wrapTop(wrapT0),
                      .sideSetCount(sideCount0), .sideSetOpt(sideOpt0), .sideSetPindirs(sidePin0));
    SpiCpha1Rom rom1 (.addr(romAddr), .instr(instr1), .wrapBottom(wrapB1), .wrapTop(wrapT1),
                      .sideSetCount(sideCount1), .sideSetOpt(sideOpt1), .sideSetPindirs(sidePin1));

    // ---------------------------------------------------------------- the block
    logic        enable = 0, progWrEn = 0, txWrEn = 0, rxRdEn = 0;
    logic [4:0]  progWrAddr = 0, wrapBottom = 0, wrapTop = 0;
    logic [15:0] progWrData = 0, clkDivInt = 16'd4;
    logic [2:0]  sideSetCount = 0;
    logic        sideSetOpt = 0, sideSetPindirs = 0;
    logic [31:0] txWrData = 0;
    logic [31:0] pinsOut, pinsDir, rxRdData;
    logic        txFull, rxEmpty;
    logic [3:0]  txLevel, rxLevel;
    logic [7:0]  irqFlags;

    logic        mosi;
    assign mosi = pinsDir[0] & pinsOut[0];
    logic sck;
    assign sck = pinsDir[1] & pinsOut[1];
    logic [1:0] csN = 2'b11;             // one chip select per slave
    logic [1:0] misoW;
    logic       miso;
    assign miso = csN[0] ? misoW[1] : misoW[0];

    PioBlock block (
        .clk(clk), .rstN(rstN), .enable(enable),
        .progWrEn(progWrEn), .progWrAddr(progWrAddr), .progWrData(progWrData),
        .wrapBottom(wrapBottom), .wrapTop(wrapTop),
        .sideSetCount(sideSetCount), .sideSetOpt(sideSetOpt), .sideSetPindirs(sideSetPindirs),
        .clkDivInt(clkDivInt), .clkDivFrac(8'd0),
        .inBase(5'd2), .outBase(5'd0), .outCount(6'd1), .setBase(5'd0), .setCount(3'd0),
        .sideBase(5'd1), .jmpPin(5'd0),
        .inShiftRight(1'b0), .outShiftRight(1'b0), .autoPush(1'b1), .autoPull(1'b1),
        .pushThresh(5'd8), .pullThresh(5'd8), .statusSel(1'b0), .statusN(4'd0),
        .pinsIn({29'd0, miso, sck, mosi}), .pinsOutInit(32'd0), .pinsDirInit(32'd3),
        .pinsOut(pinsOut), .pinsDir(pinsDir),
        .txWrEn(txWrEn), .txWrData(txWrData), .txFull(txFull), .txLevel(txLevel),
        .rxRdEn(rxRdEn), .rxRdData(rxRdData), .rxEmpty(rxEmpty), .rxLevel(rxLevel),
        .irqFlags(irqFlags), .irqClear(8'd0));

    // ---------------------------------------------------------------- slaves
    logic [31:0] slaveTx = 32'h5AC30F81;
    logic [31:0] slaveRx0, slaveRx1;
    SpiSlaveModel #(.CPHA(0)) slave0 (.csN(csN[0]), .sck(sck), .mosi(mosi), .miso(misoW[0]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx0));
    SpiSlaveModel #(.CPHA(1)) slave1 (.csN(csN[1]), .sck(sck), .mosi(mosi), .miso(misoW[1]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx1));

    // drain the RX FIFO into an array
    logic [31:0] rxWords [0:7];
    integer rxCount = 0;
    always @(posedge clk) begin
        rxRdEn <= 0;
        if (!enable) rxCount <= 0;
        else if (!rxEmpty && !rxRdEn) begin
            rxWords[rxCount] <= rxRdData; rxCount <= rxCount + 1; rxRdEn <= 1;
        end
    end

    // ---------------------------------------------------------------- one run
    integer a, k, waitClks;
    logic [31:0] masterTx;

    // Load program `mode` (0 = SpiCpha0, 1 = SpiCpha1) while the block is disabled.
    task loadProgram(input integer mode);
        begin
            enable = 0;
            for (a = 0; a < 32; a = a + 1) begin
                romAddr = a;  #1;
                progWrAddr = a;  progWrData = mode ? instr1 : instr0;
                progWrEn = 1;  @(posedge clk);
            end
            progWrEn = 0;
            wrapBottom     = mode ? wrapB1 : wrapB0;    wrapTop        = mode ? wrapT1 : wrapT0;
            sideSetCount   = mode ? sideCount1 : sideCount0;
            sideSetOpt     = mode ? sideOpt1 : sideOpt0;
            sideSetPindirs = mode ? sidePin1 : sidePin0;
        end
    endtask

    // Run four bytes through the block with the given program and divider.
    task runTransfer(input integer mode, input logic [15:0] divider, input logic [31:0] txWord);
        begin
            loadProgram(mode);
            clkDivInt = divider;
            masterTx = txWord;
            csN = mode ? 2'b01 : 2'b10;
            enable = 1;
            @(posedge clk);
            for (k = 0; k < 4; k = k + 1) begin
                txWrData <= {txWord[31 - 8 * k -: 8], 24'd0};   // frames are left-justified
                txWrEn <= 1;  @(posedge clk);
            end
            txWrEn <= 0;
            waitClks = 0;
            while (rxCount < 4 && waitClks < 4000) begin @(posedge clk); waitClks = waitClks + 1; end
            repeat (40) @(posedge clk);
            csN = 2'b11;
            repeat (4) @(posedge clk);
        end
    endtask

    task checkRun(input logic [255:0] name, input integer mode);
        begin
            check({name, " rx count"}, rxCount, 4);
            for (k = 0; k < 4; k = k + 1)
                check({name, " miso byte"}, rxWords[k], {24'd0, slaveTx[31 - 8 * k -: 8]});
            check({name, " mosi bytes"}, mode ? slaveRx1 : slaveRx0, masterTx);
            check({name, " sck idle"}, sck, 0);
        end
    endtask

    initial begin
        done = 0;  errors = 0;
        wait (rstN === 1'b1);
        runTransfer(0, 16'd4, 32'hA53CFF00);  checkRun("spi mode0 div4", 0);
        runTransfer(1, 16'd4, 32'h12345678);  checkRun("spi mode1 div4", 1);
        runTransfer(0, 16'd2, 32'hDEADBEEF);  checkRun("spi mode0 div2", 0);
        runTransfer(1, 16'd2, 32'h0F1E2D3C);  checkRun("spi mode1 div2", 1);
        done = 1;
    end
endmodule
