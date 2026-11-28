// FrameParser + ProgramLoader + PioConfigRegs + PioProgramRam, fed bytes
// directly (no UART), with frames built by hand (FrameBuild.svh).
// Checks: a good load frame (config registers, instruction words, run), reload
// while running, bad checksum, bad type, bad length, truncated frame and
// timeout, noise and a stray magic byte before a frame, and a full 32-word
// program. Status codes are checked too.
`timescale 1ns/1ps
`default_nettype none

module ProgramLoaderTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    logic clk = 0;
    always #5 clk = ~clk;
    logic rstN = 0;
    logic        byteValid = 0;
    logic [7:0]  byteData = 0;
    `include "FrameBuild.svh"

    ByteStreamIf rxBytes ();
    assign rxBytes.data  = byteData;
    assign rxBytes.valid = byteValid;
    FrameIf parsed ();
    logic   loadOk, run;
    FrameParser #(.TIMEOUT_CLKS(200)) parser (.clk(clk), .rstN(rstN), .bytes(rxBytes), .frame(parsed));

    WritePortIf #(.ADDR_W(5), .DATA_W(8))  cfgWr ();
    WritePortIf #(.ADDR_W(5), .DATA_W(16)) progWr ();
    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frame(parsed), .cfg(cfgWr), .ram(progWr), .run(run), .loadOk(loadOk));

    PioProgramCfgIf progCfg ();

    PioClockCfgIf clkCfg ();

    PioPinCfgIf pinCfg ();

    PioShiftCfgIf shiftCfg ();
    PioConfigRegs regs (.clk(clk), .rstN(rstN), .cfgWr(cfgWr),
    .progCfg(progCfg), .clkCfg(clkCfg), .pinCfg(pinCfg), .shiftCfg(shiftCfg));

    logic [4:0]  rdAddr = 0;
    logic [15:0] rdData;
    PioProgramRam ram (.clk(clk), .wr(progWr), .rdAddr(rdAddr), .rdData(rdData));

    integer okCount = 0, errCount = 0;
    logic [2:0] lastStatus = 0;
    always @(posedge clk) begin
        if (loadOk) okCount <= okCount + 1;
        if (parsed.endBad) begin errCount <= errCount + 1; lastStatus <= parsed.status; end
    end

    task checkLoaded(input integer nWords, input [255:0] name);
        integer i;
        begin
            check({name, " run"}, run, 1);
            check({name, " wrapBottom"}, progCfg.wrapBottom, 3);   check({name, " wrapTop"}, progCfg.wrapTop, 9);
            check({name, " sideSetCount"}, progCfg.sideSetCount, 3);
            check({name, " sideSetOpt"}, progCfg.sideSetOpt, 1);   check({name, " sideSetPindirs"}, progCfg.sideSetPindirs, 1);
            check({name, " clkDivInt"}, clkCfg.clkDivInt, 16'h1234);  check({name, " clkDivFrac"}, clkCfg.clkDivFrac, 8'h56);
            check({name, " inBase"}, pinCfg.inBase, 7);           check({name, " outBase"}, pinCfg.outBase, 8);
            check({name, " outCount"}, pinCfg.outCount, 31);      check({name, " setBase"}, pinCfg.setBase, 10);
            check({name, " setCount"}, pinCfg.setCount, 5);       check({name, " sideBase"}, pinCfg.sideBase, 12);
            check({name, " jmpPin"}, pinCfg.jmpPin, 13);
            check({name, " inShiftRight"}, shiftCfg.inShiftRight, 0);   check({name, " outShiftRight"}, shiftCfg.outShiftRight, 1);
            check({name, " autoPush"}, shiftCfg.autoPush, 0);       check({name, " autoPull"}, shiftCfg.autoPull, 1);
            check({name, " pushThresh"}, shiftCfg.pushThresh, 17);  check({name, " pullThresh"}, shiftCfg.pullThresh, 18);
            check({name, " pinsOutInit"}, pinCfg.pinsOutInit, 32'h44332211);
            check({name, " pinsDirInit"}, pinCfg.pinsDirInit, 32'h88776655);
            check({name, " statusSel"}, shiftCfg.statusSel, 1);     check({name, " statusN"}, shiftCfg.statusN, 10);
            check({name, " padOeInvert"}, pinCfg.padOeInvert, 8'h13);
            for (i = 0; i < nWords; i = i + 1) begin
                rdAddr = i;  #1;
                check({name, " word"}, rdData, wordOf(i));
            end
        end
    endtask

    integer err0;
    initial begin
        repeat (5) @(posedge clk);
        rstN = 1;
        idle(5);
        check("run after reset", run, 0);

        good(3);  sendFrame;
        checkLoaded(3, "good");
        check("good ok count", okCount, 1);  check("good error count", errCount, 0);

        // a load frame stops the engine as soon as its type arrives; it restarts when the frame is good
        good(5);
        sendRange(0, 3);  idle(2);
        check("run drops at load start", run, 0);
        sendRange(4, frameBytes - 1);  idle(5);
        checkLoaded(5, "reload");
        check("reload ok count", okCount, 2);

        // bad checksum (status 1): engine stays stopped
        good(3);  frame[frameBytes - 1] = frame[frameBytes - 1] ^ 8'h01;
        sendFrame;
        check("bad checksum run", run, 0);  check("bad checksum errors", errCount, 1);
        check("bad checksum status", lastStatus, 1);  check("bad checksum ok count", okCount, 2);

        // bad type (status 2), then a good frame recovers
        buildFrame(8'h7F, 3, 3);  sendFrame;
        check("bad type errors", errCount, 2);  check("bad type status", lastStatus, 2);
        good(3);  sendFrame;
        checkLoaded(3, "after bad type");

        // bad lengths (status 3); the load type already stopped the engine
        buildFrame(8'h01, 0, 0);   sendRange(0, 3);  idle(5);
        check("zero length status", lastStatus, 3);  check("zero length run", run, 0);
        buildFrame(8'h01, 33, 3);  sendRange(0, 3);  idle(5);
        check("bad length errors", errCount, 4);  check("long length status", lastStatus, 3);
        good(3);  sendFrame;
        checkLoaded(3, "after bad length");

        // truncated frame: times out (status 4), engine stays stopped
        good(3);  sendRange(0, 19);  idle(260);
        check("timeout run", run, 0);  check("timeout errors", errCount, 5);  check("timeout status", lastStatus, 4);
        good(3);  sendFrame;
        checkLoaded(3, "after timeout");

        // noise and a stray magic byte before a frame are ignored
        err0 = errCount;
        byteData <= 8'h00; byteValid <= 1; @(posedge clk); byteValid <= 0; idle(3);
        byteData <= 8'hFF; byteValid <= 1; @(posedge clk); byteValid <= 0; idle(3);
        byteData <= 8'hA5; byteValid <= 1; @(posedge clk); byteValid <= 0; idle(260);   // stray, times out quietly
        byteData <= 8'hA5; byteValid <= 1; @(posedge clk); byteValid <= 0; idle(3);     // A5 A5 5A resyncs
        good(4);  sendFrame;
        checkLoaded(4, "after noise");
        check("noise errors", errCount, err0);

        good(32);  sendFrame;
        checkLoaded(32, "32 words");

        if (errors == 0) $display("PASS: ProgramLoader testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #5000000; $display("TIMEOUT"); $finish; end
endmodule
