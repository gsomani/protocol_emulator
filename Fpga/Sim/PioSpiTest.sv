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
    logic        enable = 0;
    logic [7:0]  irqFlags;
    WritePortIf #(.ADDR_W(5), .DATA_W(16)) prog ();
    PioProgramCfgIf progCfg ();
    PioClockCfgIf clkCfg ();
    PioPinCfgIf pinCfg ();
    PioShiftCfgIf shiftCfg ();
    PioPinsIf    pins ();
    TxPortIf     tx ();
    RxPortIf     rx ();

    // fixed settings of the SPI programs; wrap and side-set come from the loaded ROM
    initial begin
        prog.wrEn = 0;  prog.addr = 0;  prog.data = 0;
        progCfg.wrapBottom = 0;  progCfg.wrapTop = 0;
        progCfg.sideSetCount = 0;  progCfg.sideSetOpt = 0;  progCfg.sideSetPindirs = 0;
        clkCfg.clkDivInt = 16'd4;  clkCfg.clkDivFrac = 0;
        pinCfg.inBase = 2;  pinCfg.outBase = 0;  pinCfg.outCount = 1;  pinCfg.setBase = 0;  pinCfg.setCount = 0;
        pinCfg.sideBase = 1;  pinCfg.jmpPin = 0;
        shiftCfg.inShiftRight = 0;  shiftCfg.outShiftRight = 0;  shiftCfg.autoPush = 1;  shiftCfg.autoPull = 1;
        shiftCfg.pushThresh = 8;  shiftCfg.pullThresh = 8;  shiftCfg.statusSel = 0;  shiftCfg.statusN = 0;
        pinCfg.pinsOutInit = 0;  pinCfg.pinsDirInit = 3;  pinCfg.padOeInvert = 0;
        tx.wrEn = 0;  tx.wrData = 0;  rx.rdEn = 0;
    end

    logic        mosi;
    assign mosi = pins.pinsDir[0] & pins.pinsOut[0];
    logic sck;
    assign sck = pins.pinsDir[1] & pins.pinsOut[1];
    logic [1:0] csN = 2'b11;             // one chip select per slave
    logic [1:0] misoW;
    logic       miso;
    assign miso = csN[0] ? misoW[1] : misoW[0];
    assign pins.pinsIn = {29'd0, miso, sck, mosi};

    PioBlock block (
        .clk(clk), .rstN(rstN), .enable(enable), .prog(prog),
        .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg), .pins(pins),
        .tx(tx), .rx(rx), .irqFlags(irqFlags), .irqClear(8'd0));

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
        rx.rdEn <= 0;
        if (!enable) rxCount <= 0;
        else if (!rx.empty && !rx.rdEn) begin
            rxWords[rxCount] <= rx.rdData; rxCount <= rxCount + 1; rx.rdEn <= 1;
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
                prog.addr = a;  prog.data = mode ? instr1 : instr0;
                prog.wrEn = 1;  @(posedge clk);
            end
            prog.wrEn = 0;
            progCfg.wrapBottom     = mode ? wrapB1 : wrapB0;    progCfg.wrapTop        = mode ? wrapT1 : wrapT0;
            progCfg.sideSetCount   = mode ? sideCount1 : sideCount0;
            progCfg.sideSetOpt     = mode ? sideOpt1 : sideOpt0;
            progCfg.sideSetPindirs = mode ? sidePin1 : sidePin0;
        end
    endtask

    // Run four bytes through the block with the given program and divider.
    task runTransfer(input integer mode, input logic [15:0] divider, input logic [31:0] txWord);
        begin
            loadProgram(mode);
            clkCfg.clkDivInt = divider;
            masterTx = txWord;
            csN = mode ? 2'b01 : 2'b10;
            enable = 1;
            @(posedge clk);
            for (k = 0; k < 4; k = k + 1) begin
                tx.wrData <= {txWord[31 - 8 * k -: 8], 24'd0};   // frames are left-justified
                tx.wrEn <= 1;  @(posedge clk);
            end
            tx.wrEn <= 0;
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
