// Testbench for PioEngine: ISA sweep, autopush/autopull, and the real
// UartTx/UartRx programs in loopback (plain 1.0 divider, and the 29+76/256
// divider the FPGA uses for 115200 baud at 27 MHz), plus a framing error.
`timescale 1ns/1ps
`default_nettype none

module PioEngineTb;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rstN = 0;
    integer errors = 0;

    task check(input [255:0] name, input [31:0] got, input [31:0] want);
        if (got !== want) begin
            errors = errors + 1;
            $display("FAIL %0s: got %h want %h", name, got, want);
        end
    endtask

    genvar g;

    // ------------------------------------------------------------ ISA sweep (two programs)
    reg  [1:0]  isaEn = 2'b00;
    reg  [1:0]  isaTxWr = 2'b00;
    reg  [31:0] isaTxData [0:1];
    wire [1:0]  isaRxEmpty;
    reg  [1:0]  isaRxRd = 2'b00;
    wire [31:0] isaRxData [0:1];
    wire [31:0] isaOut [0:1];
    wire [31:0] isaDir [0:1];
    wire [7:0]  isaIrq [0:1];
    wire [1:0]  isaTxFull;
    generate
        for (g = 0; g < 2; g = g + 1) begin : isaSet
            wire [4:0] addr; wire [15:0] instr;
            wire [4:0] wb, wt; wire [2:0] sc; wire so, sp;
            if (g == 0) begin : romA
                TestIsaARom rom(.addr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp));
            end else begin : romB
                TestIsaBRom rom(.addr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp));
            end
            wire [3:0] txLvl, rxLvl;
            PioEngine #(.SM_ID(0)) eng (
                .clk(clk), .rstN(rstN), .enable(isaEn[g]), .clkDivInt(16'd1), .clkDivFrac(8'd0),
                .instrAddr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp),
                .inBase(5'd0), .outBase(5'd0), .outCount(6'd8), .setBase(5'd0), .setCount(3'd5),
                .sideBase(5'd8), .jmpPin(5'd0),
                .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b0), .autoPull(1'b0),
                .pushThresh(5'd0), .pullThresh(5'd0), .statusSel(1'b0), .statusN(4'd0),
                .pinsIn(32'h0000_00A5), .pinsOutInit(32'd0), .pinsDirInit(32'd0),
                .pinsOut(isaOut[g]), .pinsDir(isaDir[g]),
                .txWrEn(isaTxWr[g]), .txWrData(isaTxData[g]), .txFull(isaTxFull[g]), .txLevel(txLvl),
                .rxRdEn(isaRxRd[g]), .rxRdData(isaRxData[g]), .rxEmpty(isaRxEmpty[g]), .rxLevel(rxLvl),
                .irqFlags(isaIrq[g]), .irqClear(8'd0));
        end
    endgenerate

    reg [31:0] isaWords [0:1][0:15]; integer isaCount0 = 0, isaCount1 = 0;
    always @(posedge clk) begin
        isaRxRd <= 2'b00;
        if (!isaRxEmpty[0] && !isaRxRd[0]) begin isaWords[0][isaCount0] <= isaRxData[0]; isaCount0 <= isaCount0 + 1; isaRxRd[0] <= 1; end
        if (!isaRxEmpty[1] && !isaRxRd[1]) begin isaWords[1][isaCount1] <= isaRxData[1]; isaCount1 <= isaCount1 + 1; isaRxRd[1] <= 1; end
    end

    // ------------------------------------------------------------ autopush / autopull
    wire [4:0] auAddr; wire [15:0] auInstr;
    wire [4:0] auWb, auWt; wire [2:0] auSc; wire auSo, auSp;
    TestAutoRom auRom(.addr(auAddr), .instr(auInstr), .wrapBottom(auWb), .wrapTop(auWt),
                      .sideSetCount(auSc), .sideSetOpt(auSo), .sideSetPindirs(auSp));
    wire [31:0] auOut, auDir, auRxData; wire auRxEmpty;
    reg  auEn = 0, auTxWr = 0; reg [31:0] auTxData = 0; reg auRxRd = 0;
    wire auTxFull; wire [3:0] auTxLvl, auRxLvl; wire [7:0] auIrq;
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
    reg [31:0] auWords [0:7]; integer auCount = 0;
    always @(posedge clk) begin
        auRxRd <= 0;
        if (!auRxEmpty && !auRxRd) begin
            auWords[auCount] <= auRxData; auCount <= auCount + 1; auRxRd <= 1;
        end
    end

    // ------------------------------------------------------------ UART loopback pairs
    // Pair A: divider 1.0.  Pair B: divider 29 + 76/256 (115200 baud at 27 MHz).
    // UART pairs share this config; only the divider differs.
    reg  [1:0]  uartEn = 2'b00;
    reg  [7:0]  txByteReg [0:1];
    reg  [1:0]  txWr = 0;
    wire [1:0]  txFullW;
    wire [1:0]  rxEmptyW;
    reg  [1:0]  rxRd = 0;
    wire [31:0] rxWord [0:1];
    wire [1:0]  lineW;
    wire [7:0]  rxIrq [0:1];

    generate
        for (g = 0; g < 2; g = g + 1) begin : pair
            wire [4:0] txAddr, rxAddr; wire [15:0] txInstr, rxInstr;
            wire [4:0] txWb, txWt, rxWb, rxWt; wire [2:0] txSc, rxSc;
            wire txSo, txSp, rxSo, rxSp;
            UartTxRom txRom(.addr(txAddr), .instr(txInstr), .wrapBottom(txWb), .wrapTop(txWt),
                            .sideSetCount(txSc), .sideSetOpt(txSo), .sideSetPindirs(txSp));
            UartRxRom rxRom(.addr(rxAddr), .instr(rxInstr), .wrapBottom(rxWb), .wrapTop(rxWt),
                            .sideSetCount(rxSc), .sideSetOpt(rxSo), .sideSetPindirs(rxSp));
            wire [31:0] txPins, txDirs, rxPinsOut, rxDirs;
            wire [3:0]  txLvl, rxLvl, rxTxLvl;
            wire [7:0]  txIrq;
            wire [31:0] unusedTxRx; wire unusedTxEmpty; wire rxTxFull;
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
    reg [7:0] msg [0:5];
    integer sentA = 0, sentB = 0, gotA = 0, gotB = 0;
    reg [7:0] recvA [0:7]; reg [7:0] recvB [0:7];
    always @(posedge clk) begin
        txWr <= 2'b00;
        if (uartEn[0] && !txFullW[0] && sentA < 6 && !txWr[0]) begin txByteReg[0] <= msg[sentA]; txWr[0] <= 1; sentA <= sentA + 1; end
        if (uartEn[1] && !txFullW[1] && sentB < 6 && !txWr[1]) begin txByteReg[1] <= msg[sentB]; txWr[1] <= 1; sentB <= sentB + 1; end
        rxRd <= 2'b00;
        if (!rxEmptyW[0] && !rxRd[0]) begin recvA[gotA] <= rxWord[0][31:24]; gotA <= gotA + 1; rxRd[0] <= 1; end
        if (!rxEmptyW[1] && !rxRd[1]) begin recvB[gotB] <= rxWord[1][31:24]; gotB <= gotB + 1; rxRd[1] <= 1; end
    end

    // Independent check of the TX waveform on pair A (8 clk per bit): the first
    // frame must be 'H' = 0x48, LSB first, start low, stop high. This does not
    // rely on the RX engine, so a timing bug common to both cannot hide.
    integer wk;
    reg [7:0] wfByte;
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

    // ------------------------------------------------------------ framing error
    reg errLine = 1;
    wire [4:0] feAddr; wire [15:0] feInstr;
    wire [4:0] feWb, feWt; wire [2:0] feSc; wire feSo, feSp;
    UartRxRom feRom(.addr(feAddr), .instr(feInstr), .wrapBottom(feWb), .wrapTop(feWt),
                    .sideSetCount(feSc), .sideSetOpt(feSo), .sideSetPindirs(feSp));
    wire [31:0] feOut, feDir, feRxData; wire feRxEmpty, feTxFull; wire [3:0] feTxLvl, feRxLvl; wire [7:0] feIrq;
    reg feEn = 0;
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
    task sendFrame(input [7:0] b, input goodStop);
        integer k;
        begin
            errLine = 0; repeat (16) @(posedge clk);
            for (k = 0; k < 8; k = k + 1) begin errLine = b[k]; repeat (16) @(posedge clk); end
            errLine = goodStop; repeat (16) @(posedge clk);
            errLine = 1; repeat (32) @(posedge clk);
        end
    endtask

    // ------------------------------------------------------------ run
    integer n;
    reg [31:0] expA [0:6];
    reg [31:0] expB [0:4];
    initial begin
        msg[0]="H"; msg[1]="e"; msg[2]="l"; msg[3]="l"; msg[4]="o"; msg[5]=8'h55;
        expA[0]=32'h00000015; expA[1]=32'hFFFFFFEA; expA[2]=32'hA8000000; expA[3]=32'h01230000;
        expA[4]=32'hFFFFFFFF; expA[5]=32'hA5000000; expA[6]=32'h00000007;
        expB[0]=32'h0000BEEF; expB[1]=32'h0000DEAD; expB[2]=32'h00123456; expB[3]=32'h00000009;
        expB[4]=32'h00000011;

        repeat (5) @(posedge clk); rstN = 1;
        // preload the ISA and autopush test TX FIFOs while disabled... FIFOs clear while disabled,
        // so enable first and push on the next cycles; the programs block on `pull` until data arrives.
        isaEn = 2'b11; auEn = 1;
        @(posedge clk); isaTxWr[1] <= 1; isaTxData[1] <= 32'hDEADBEEF;
        @(posedge clk); isaTxData[1] <= 32'h12345678;
        @(posedge clk); isaTxData[1] <= 32'h0000E029; auTxWr <= 1; auTxData <= 32'hCAFEBABE;
        @(posedge clk); isaTxWr[1] <= 0; auTxData <= 32'h11223344;
        @(posedge clk); auTxWr <= 0;

        repeat (300) @(posedge clk);

        // ISA results
        check("isaA count", isaCount0, 7);
        for (n = 0; n < 7; n = n + 1) check("isaA word", isaWords[0][n], expA[n]);
        check("isaB count", isaCount1, 5);
        for (n = 0; n < 5; n = n + 1) check("isaB word", isaWords[1][n], expB[n]);
        check("isaB pinsOut", isaOut[1], 32'h0000017F);
        check("isaB pinsDir", isaDir[1], 32'h00000003);
        check("isaB irq", {24'd0, isaIrq[1]}, 32'h40);

        // autopush / autopull
        check("auto count", auCount, 4);
        check("auto R0", auWords[0], 32'h1A1A0000);
        check("auto R1", auWords[1], 32'h000000BE);
        check("auto R2", auWords[2], 32'h000000BA);
        check("auto R3", auWords[3], 32'h00000044);

        // UART loopback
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

        // framing error: good byte, bad-stop byte (dropped, IRQ 4+SM = flag 5), good byte
        feEn = 1; repeat (4) @(posedge clk);
        sendFrame(8'h3C, 1);
        check("fe level after good", feRxLvl, 1);
        sendFrame(8'hA7, 0);
        check("fe level after bad", feRxLvl, 1);
        check("fe irq flag 5", {24'd0, feIrq}, 32'h20);
        sendFrame(8'h96, 1);
        check("fe level after 2nd good", feRxLvl, 2);

        if (errors == 0) $display("PASS: PioEngine testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #20000000; $display("TIMEOUT"); $finish; end
endmodule
