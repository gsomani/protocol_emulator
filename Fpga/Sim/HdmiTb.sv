// Testbench for VideoTiming and TmdsEncoder: checks frame geometry and that
// every data byte survives encode -> TMDS decode, with bounded DC disparity.
`timescale 1ns/1ps
module HdmiTb;
    logic clk = 0;
    always #20 clk = ~clk;
    logic       rstN = 0;

    logic       de, hSync, vSync;
    logic [9:0] x, y;
    VideoTiming timing (.clk(clk), .rstN(rstN), .de(de), .hSync(hSync), .vSync(vSync), .x(x), .y(y));

    // Encoder under test, fed a byte sequence covering all values several times.
    logic [7:0] data = 8'd0;
    logic       encDe = 1'b0;
    logic [9:0] q;
    TmdsEncoder enc (.clk(clk), .rstN(rstN), .data(data), .ctrl(2'b01), .de(encDe), .q(q));

    // Reference TMDS decoder
    function automatic logic [7:0] decode(input logic [9:0] s);
        logic [7:0] d;
        begin
            d = s[9] ? ~s[7:0] : s[7:0];
            decode[0] = d[0];
            decode[1] = s[8] ? d[1] ^ d[0] : ~(d[1] ^ d[0]);
            decode[2] = s[8] ? d[2] ^ d[1] : ~(d[2] ^ d[1]);
            decode[3] = s[8] ? d[3] ^ d[2] : ~(d[3] ^ d[2]);
            decode[4] = s[8] ? d[4] ^ d[3] : ~(d[4] ^ d[3]);
            decode[5] = s[8] ? d[5] ^ d[4] : ~(d[5] ^ d[4]);
            decode[6] = s[8] ? d[6] ^ d[5] : ~(d[6] ^ d[5]);
            decode[7] = s[8] ? d[7] ^ d[6] : ~(d[7] ^ d[6]);
        end
    endfunction

    integer errors = 0;
    integer i, j, ones, runDisp, maxDisp = 0;
    logic       expValid = 0;
    logic [7:0] expByte  = 0;

    // Frame geometry measurement
    integer hCnt = 0, vLines = 0, lastHFall = -1, hPeriod = 0, vPeriod = 0, lastVFall = -1, clkCount = 0;
    logic hPrev = 1, vPrev = 1;
    integer deCount = 0;

    always @(posedge clk) begin
        clkCount <= clkCount + 1;
        hPrev <= hSync; vPrev <= vSync;
        if (hPrev && !hSync) begin
            if (lastHFall >= 0) hPeriod <= clkCount - lastHFall;
            lastHFall <= clkCount;
        end
        if (vPrev && !vSync) begin
            if (lastVFall >= 0) vPeriod <= clkCount - lastVFall;
            lastVFall <= clkCount;
        end
        if (de) deCount <= deCount + 1;
    end

    // Encoder check: expected byte is the one presented one clock earlier.
    always @(posedge clk) begin
        expValid <= encDe;
        expByte  <= data;
        if (expValid) begin
            if (decode(q) !== expByte) begin
                errors = errors + 1;
                if (errors < 10) $display("FAIL decode: sent %02x symbol %b got %02x", expByte, q, decode(q));
            end
            ones = 0;
            for (j = 0; j < 10; j = j + 1) ones = ones + q[j];
            runDisp = runDisp + (2 * ones - 10);
            if (runDisp > maxDisp) maxDisp = runDisp;
            if (-runDisp > maxDisp) maxDisp = -runDisp;
        end
    end

    initial begin
        runDisp = 0;
        #100 rstN = 1;
        // all byte values, 4 passes, in a scrambled order
        encDe = 1;
        for (i = 0; i < 1024; i = i + 1) begin
            data = (i * 37 + (i >> 8) * 11) & 8'hFF;
            @(posedge clk); #1;
        end
        encDe = 0;
        // run two full video frames
        #(40 * 800 * 525 * 21 / 10 + 1000);
        if (hPeriod !== 800) begin errors = errors + 1; $display("FAIL hPeriod %0d", hPeriod); end
        if (vPeriod !== 800 * 525) begin errors = errors + 1; $display("FAIL vPeriod %0d", vPeriod); end
        if (maxDisp > 10) begin errors = errors + 1; $display("FAIL running disparity reached %0d", maxDisp); end
        $display("hPeriod=%0d clocks, vPeriod=%0d clocks, max |disparity|=%0d, de clocks=%0d",
                 hPeriod, vPeriod, maxDisp, deCount);
        if (errors == 0) $display("PASS: HdmiTb");
        else             $display("FAIL: HdmiTb (%0d errors)", errors);
        $finish;
    end
endmodule
