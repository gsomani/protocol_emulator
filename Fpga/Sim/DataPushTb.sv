// FrameParser + ProgramLoader + DataPush, fed bytes directly. A load frame
// starts the "engine" (run); data frames then push words into a stub TX FIFO.
// Checks: refused with status 5 while stopped, pushed words and status 0, a
// data frame leaves the running program alone, refused with status 6 when the
// FIFO is too full, bad checksum / length / timeout push nothing, and the
// largest frame (8 words).
`timescale 1ns/1ps
`default_nettype none

module DataPushTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    logic clk = 0;
    always #5 clk = ~clk;
    logic rstN = 0;
    logic        byteValid = 0;
    logic [7:0]  byteData = 0;
    `include "FrameBuild.svh"

    logic        frameStart, payloadValid, endOk, endBad, loadOk, run;
    logic [7:0]  frameType, payloadByte;
    logic [5:0]  frameLen;
    logic [6:0]  payloadIdx;
    logic [2:0]  status;
    FrameParser #(.TIMEOUT_CLKS(200)) parser (
        .clk(clk), .rstN(rstN), .byteValid(byteValid), .byteData(byteData),
        .frameStart(frameStart), .frameType(frameType), .frameLen(frameLen),
        .payloadValid(payloadValid), .payloadIdx(payloadIdx), .payloadByte(payloadByte),
        .endOk(endOk), .endBad(endBad), .status(status));

    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frameStart(frameStart), .frameType(frameType),
        .payloadValid(payloadValid), .payloadIdx(payloadIdx), .payloadByte(payloadByte), .endOk(endOk),
        .cfgWrEn(), .cfgAddr(), .cfgData(), .ramWrEn(), .ramWrAddr(), .ramWrData(), .run(run), .loadOk(loadOk));

    logic [3:0]  txLevel = 0;
    logic        txWrEn, done;
    logic [31:0] txWrData;
    logic [2:0]  doneStatus;
    DataPush #(.DEPTH(8)) push (
        .clk(clk), .rstN(rstN), .frameType(frameType), .frameLen(frameLen),
        .payloadValid(payloadValid), .payloadIdx(payloadIdx), .payloadByte(payloadByte), .endOk(endOk),
        .run(run), .txLevel(txLevel), .txWrEn(txWrEn), .txWrData(txWrData),
        .done(done), .status(doneStatus));

    logic [31:0] pushed [0:15];
    integer pushCount = 0, doneCount = 0, badCount = 0;
    logic [2:0] lastDone = 7, lastBad = 7;
    always @(posedge clk) begin
        if (txWrEn) begin pushed[pushCount] <= txWrData; pushCount <= pushCount + 1; end
        if (done) begin doneCount <= doneCount + 1; lastDone <= doneStatus; end
        if (endBad) begin badCount <= badCount + 1; lastBad <= status; end
    end

    integer base, i;
    initial begin
        repeat (5) @(posedge clk);
        rstN = 1;
        idle(5);

        // engine stopped: refused with status 5, nothing pushed
        buildData(3, 3);  sendFrame;
        check("stopped done", doneCount, 1);  check("stopped status", lastDone, 5);
        check("stopped pushed", pushCount, 0);

        good(3);  sendFrame;
        check("run", run, 1);

        // running: words pushed in order, status 0, engine keeps running
        buildData(3, 3);  sendFrame;
        check("done count", doneCount, 2);  check("done status", lastDone, 0);
        check("pushed count", pushCount, 3);
        for (i = 0; i < 3; i = i + 1) check("pushed word", pushed[i], dataWord(i));
        check("run kept", run, 1);

        // FIFO nearly full (level 6 + 3 words > 8): refused whole, status 6
        base = pushCount;  txLevel = 6;
        buildData(3, 3);  sendFrame;
        check("full status", lastDone, 6);  check("full pushed", pushCount - base, 0);
        txLevel = 5;                                    // 5 + 3 = 8 fits exactly
        buildData(3, 3);  sendFrame;
        check("exact fit status", lastDone, 0);  check("exact fit pushed", pushCount - base, 3);
        txLevel = 0;

        // bad checksum: nothing pushed, status 1
        base = pushCount;
        buildData(2, 2);  frame[frameBytes - 1] = frame[frameBytes - 1] ^ 8'h10;  sendFrame;
        check("bad checksum status", lastBad, 1);  check("bad checksum pushed", pushCount - base, 0);

        // bad lengths: 0 and 9 words, status 3
        buildData(0, 0);  sendRange(0, 3);  idle(5);
        check("zero length status", lastBad, 3);
        buildData(9, 0);  sendRange(0, 3);  idle(5);
        check("long length status", lastBad, 3);  check("bad count", badCount, 3);

        // truncated frame: times out (status 4), nothing pushed
        buildData(3, 3);  sendRange(0, 8);  idle(260);
        check("timeout status", lastBad, 4);  check("timeout pushed", pushCount - base, 0);

        // largest frame: 8 words
        base = pushCount;
        buildData(8, 8);  sendFrame;  idle(10);          // one word per clock after the checksum
        check("max status", lastDone, 0);  check("max pushed", pushCount - base, 8);
        for (i = 0; i < 8; i = i + 1) check("max word", pushed[base + i], dataWord(i));
        check("run still", run, 1);

        if (errors == 0) $display("PASS: DataPush testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #5000000; $display("TIMEOUT"); $finish; end
endmodule
