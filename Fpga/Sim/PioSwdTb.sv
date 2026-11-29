// SWD master through PioLoadCore at real timing (27 MHz clock, 115200 baud): the Swd program
// and the primitive frames come from Tools/PioLoad.py and Tools/PioSwd.py (Build/Frames/Swd*.hex,
// the plan with the RX word counts in Swd_rx.txt) and go in bit by bit on uartRx; the
// acknowledgements and RX words come out of uartTx. SWCLK is pad 0 and SWDIO pad 1 (PioPads,
// push-pull, with the bus pulled up) and a SwdTargetModel is the debug port.
// The script (PioSwd.py scriptPhases):
//   line reset, JTAG-to-SWD, line reset, TARGETSEL with the model's ID (nothing answers it)
//   read DPIDR       -> WAIT (the model's first answer), abort, then OK and the IDCODE 0BC12477
//   write CTRL/STAT 50000000, read it back -> F0000000 (the power-up requests are acknowledged)
//   write SELECT 00000010
// and the testbench checks every word that comes back, the bit timing the target saw (parity,
// acknowledge codes) and that the DP ended up with the written values.
`timescale 1ns/1ps
`default_nettype none

module PioSwdTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    localparam real BIT_NS = 8680.5556;   // 115200 baud
    localparam integer RESP_BYTES = 2048, WAIT_CLOCKS = 6000000;
    localparam integer MAX_FRAMES = 24, SLOTS = MAX_FRAMES + 1;

    logic clk = 0;
    always #18.5185 clk = ~clk;           // 27 MHz
    logic rstN = 0;
    logic uartRx = 1, uartTx;
    logic run, frameOk, frameError, uartFrameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    tri1 [1:0] bus;                       // bus[0] = SWCLK, bus[1] = SWDIO
    PioPads #(.N_PADS(2)) pads (
        .pad(bus), .enable(run), .oeInvert(padOeInvert[1:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

    PioLoadCore core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    SwdTargetModel #(.WAIT_FIRST(1)) target (.swclk(bus[0]), .swdio(bus[1]));

    `include "HostLinkTb.svh"

    // a logic analyzer like the Pico's SwdCapture firmware: SWDIO about 90 ns after every falling SWCLK edge
    reg samples [0:65535];
    integer sampleCount = 0, sampleFile, sw, sb;
    reg [31:0] sampleWord;
    always @(negedge bus[0]) begin
        #90;
        samples[sampleCount % 65536] = bus[1];
        sampleCount = sampleCount + 1;
    end
    task writeCapture;
        begin
            sampleFile = $fopen("Build/SwdCapture.txt", "w");
            $fwrite(sampleFile, "SwdCapture: begin words=%0d\n", (sampleCount + 31) / 32);
            for (sw = 0; sw < (sampleCount + 31) / 32; sw = sw + 1) begin
                sampleWord = 0;
                for (sb = 0; sb < 32; sb = sb + 1)
                    sampleWord[31 - sb] = (sw * 32 + sb < sampleCount) ? samples[sw * 32 + sb] : 1'b0;
                if (sw % 8 == 0) $fwrite(sampleFile, "SwdCapture: data ");
                $fwrite(sampleFile, "%h", sampleWord);
                if (sw % 8 == 7 || sw == (sampleCount + 31) / 32 - 1) $fwrite(sampleFile, "\n");
                else $fwrite(sampleFile, " ");
            end
            $fwrite(sampleFile, "SwdCapture: end\n");
            $fclose(sampleFile);
        end
    endtask

    // ------------------------------------------------------------ frames from the Python tools
    integer rxWords [0:MAX_FRAMES];
    integer frameCount;
    reg [8 * 40 - 1:0] fileName;

    task readSlot(input integer slot);
        begin
            frameBytes[slot] = 0;
            if (slot == 0) fd = $fopen("Build/Frames/SwdLoad.hex", "r");
            else begin
                $sformat(fileName, "Build/Frames/Swd_%0d.hex", slot - 1);
                fd = $fopen(fileName, "r");
            end
            while ($fscanf(fd, "%h", nextFileByte) == 1) begin
                frames[slot * 128 + frameBytes[slot]] = nextFileByte[7:0];
                frameBytes[slot] = frameBytes[slot] + 1;
            end
            $fclose(fd);
        end
    endtask

    // the words the script gets back, in order (see PioSwd.py scriptPhases)
    logic [31:0] expected [0:15];
    integer ei = 0, w;
    initial begin
        expected[0]  = 32'hF0000000;  expected[1]  = 32'h80000000;    // TARGETSEL: ack phase and one more turnaround read a floating (high) line
        expected[2]  = 32'h50000000;                                  // DPIDR request: turnaround 1, ACK = WAIT (010)
        expected[3]  = 32'h80000000;                                  // abort: the turnaround
        expected[4]  = 32'h30000000;                                  // DPIDR request again: ACK = OK (001)
        expected[5]  = 32'h0BC12477;  expected[6]  = 32'h80000000;    // the IDCODE; its parity (0) and the turnaround
        expected[7]  = 32'h30000000;                                  // CTRL/STAT write request: OK
        expected[8]  = 32'h80000000;                                  // turnaround before the data
        expected[9]  = 32'h30000000;                                  // CTRL/STAT read request: OK
        expected[10] = 32'hF0000000;  expected[11] = 32'h80000000;    // 50000000 plus the two acknowledge bits; parity (0) and turnaround
        expected[12] = 32'h30000000;                                  // SELECT write request: OK
        expected[13] = 32'h80000000;                                  // turnaround
    end

    initial begin
        for (slotIdx = 0; slotIdx <= MAX_FRAMES; slotIdx = slotIdx + 1) begin frameBytes[slotIdx] = 0; rxWords[slotIdx] = 0; end
        fd = $fopen("Build/Frames/Swd_rx.txt", "r");
        frameCount = 0;
        while ($fscanf(fd, "%d", nextFileByte) == 1) begin rxWords[frameCount + 1] = nextFileByte; frameCount = frameCount + 1; end
        $fclose(fd);
        for (slotIdx = 0; slotIdx <= frameCount; slotIdx = slotIdx + 1) readSlot(slotIdx);
        repeat (5) @(posedge clk);
        rstN = 1;
        repeat (10) @(posedge clk);
        check("frames read", frameCount, 13);
        check("load frame", frameBytes[0] > 50, 1);
        check("idle SWCLK/SWDIO", {bus[1], bus[0]}, 2'b11);

        sendSlot(0, "load");
        check("run", run, 1);
        check("pad inversion off", padOeInvert[1:0], 2'b00);
        repeat (20) @(posedge clk);
        check("SWCLK idles high", bus[0], 1);
        check("SWDIO released (pulled up)", bus[1], 1);

        for (slotIdx = 1; slotIdx <= frameCount; slotIdx = slotIdx + 1) begin
            sendSlot(slotIdx, "frame");
            for (w = 0; w < rxWords[slotIdx]; w = w + 1) begin
                nextWord;
                check("word", gotWord, expected[ei]);
                if (gotWord !== expected[ei]) $display("  (frame %0d, word %0d, expected index %0d)", slotIdx - 1, w, ei);
                ei = ei + 1;
            end
        end
        check("all words checked", ei, 14);

        repeat (100) @(posedge clk);
        // what the debug port saw
        check("line resets seen", target.resetCount, 2);
        check("select sequence read as one bad request", target.badRequestCount, 1);
        check("TARGETSEL writes", target.tselCount, 1);
        check("target selected", target.selected, 1);
        check("requests", target.requestCount, 6);                    // TARGETSEL, DPIDR x2, CTRL/STAT x2, SELECT
        check("WAIT answers", target.waitCount, 1);
        check("OK answers", target.okCount, 4);
        check("data parity errors", target.dataParityErrors, 0);
        check("CTRL/STAT", target.ctrlStat, 32'h50000000);
        check("SELECT", target.select, 32'h00000010);
        check("last write data", target.lastWriteData, 32'h00000010);
        check("SWCLK idles high at the end", bus[0], 1);
        check("SWDIO idles low (driven by the host after a write phase)", bus[1], 0);

        repeat (2000) @(posedge clk);
        check("no stray words", wordHead, wordTail);
        check("no stray frames", respCount, rp);
        check("uart errors", uartErrCount, 0);

        writeCapture;
        check("samples captured", sampleCount > 400, 1);

        if (errors == 0) $display("PASS: PioSwd testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #2000000000; $display("TIMEOUT"); $finish; end
endmodule
