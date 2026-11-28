// HostResponder with a stub RX FIFO and an always-ready (or throttled) byte sink.
// Checks the exact bytes of acknowledgements and RX data frames, the checksum,
// that words are popped in order, acknowledgement priority over data, the cap
// on words per frame, and that a slow transmitter (txReady low most of the
// time) does not corrupt anything.
`timescale 1ns/1ps
`default_nettype none

module HostResponderTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    logic clk = 0;
    always #5 clk = ~clk;
    logic rstN = 0;

    // stub FIFO of up to 16 words
    logic [31:0] fifo [0:15];
    integer head = 0, tail = 0;
    logic        ackValid = 0;
    logic [2:0]  ackStatus = 0;
    logic        txReady = 1;
    logic [31:0] level;
    assign level = tail - head;

    RxPortIf     rx ();
    ByteStreamIf txBytes ();
    assign rx.empty  = (level == 0);
    assign rx.level  = (level > 15) ? 4'd15 : 4'(level);
    assign rx.rdData = fifo[head[3:0]];
    assign txBytes.ready = txReady;
    HostResponder #(.MAX_WORDS(4)) dut (
        .clk(clk), .rstN(rstN), .ackValid(ackValid), .ackStatus(ackStatus), .rx(rx), .out(txBytes));

    always @(posedge clk) if (rx.rdEn) head <= head + 1;

    // capture every byte taken
    logic [7:0] out [0:255];
    integer outCount = 0;
    always @(posedge clk) if (txBytes.valid && txReady) begin out[outCount] <= txBytes.data; outCount <= outCount + 1; end

    // throttle: txReady high one clock in N when slow is set
    logic slow = 0;
    integer tick = 0;
    always @(posedge clk) begin
        tick <= tick + 1;
        txReady <= slow ? (tick % 7 == 0) : 1'b1;
    end

    task push(input logic [31:0] w);
        begin fifo[tail[3:0]] = w; tail = tail + 1; end
    endtask

    task ack(input logic [2:0] st);
        begin ackStatus <= st; ackValid <= 1; @(posedge clk); ackValid <= 0; end
    endtask

    task checkSum(input integer first, input integer last, input [255:0] name);
        integer i;
        logic [7:0] s;
        begin
            s = 0;
            for (i = first + 2; i <= last; i = i + 1) s = s + out[i];
            check({name, " checksum"}, s, 0);
        end
    endtask

    integer base, k;
    initial begin
        repeat (5) @(posedge clk);
        rstN = 1;
        repeat (5) @(posedge clk);

        // acknowledgement, status 0 and status 6
        base = outCount;
        ack(3'd0);  repeat (30) @(posedge clk);
        check("ack length", outCount - base, 6);
        check("ack b0", out[base], 8'hA5);  check("ack b1", out[base + 1], 8'h5A);
        check("ack type", out[base + 2], 8'h81);  check("ack len", out[base + 3], 8'h01);
        check("ack status", out[base + 4], 0);  check("ack cs", out[base + 5], 8'h7E);
        checkSum(base, base + 5, "ack0");
        base = outCount;
        ack(3'd6);  repeat (30) @(posedge clk);
        check("ack6 status", out[base + 4], 6);  check("ack6 cs", out[base + 5], 8'h78);
        checkSum(base, base + 5, "ack6");

        // two words: one frame of n = 2
        base = outCount;
        push(32'h11223344);  push(32'h55667788);
        repeat (60) @(posedge clk);
        check("data length", outCount - base, 4 + 8 + 1);
        check("data type", out[base + 2], 8'h82);  check("data n", out[base + 3], 2);
        check("word0 b0", out[base + 4], 8'h44);  check("word0 b3", out[base + 7], 8'h11);
        check("word1 b0", out[base + 8], 8'h88);  check("word1 b3", out[base + 11], 8'h55);
        checkSum(base, base + 12, "data2");
        check("fifo drained", level, 0);

        // six words: capped at 4 per frame, so two frames (4 + 2)
        base = outCount;
        for (k = 0; k < 6; k = k + 1) push(32'hF0000000 + k);
        repeat (150) @(posedge clk);
        check("capped length", outCount - base, (4 + 16 + 1) + (4 + 8 + 1));
        check("first frame n", out[base + 3], 4);
        check("second frame n", out[base + 21 + 3], 2);
        check("word 3", out[base + 4 + 12], 8'h03);  check("word 3 top", out[base + 4 + 15], 8'hF0);
        check("word 4", out[base + 21 + 4], 8'h04);
        checkSum(base, base + 20, "frame A");  checkSum(base + 21, base + 33, "frame B");
        check("capped drained", level, 0);

        // acknowledgement goes before data that is already waiting
        base = outCount;
        push(32'hCAFEBABE);  ack(3'd2);
        repeat (80) @(posedge clk);
        check("ack first type", out[base + 2], 8'h81);  check("ack first status", out[base + 4], 2);
        check("then data type", out[base + 6 + 2], 8'h82);  check("then data word", out[base + 6 + 4], 8'hBE);

        // slow transmitter: same bytes, nothing lost or reordered
        slow = 1;
        base = outCount;
        push(32'h01020304);  push(32'h05060708);  ack(3'd5);
        repeat (1500) @(posedge clk);
        check("slow length", outCount - base, 6 + 4 + 8 + 1);
        check("slow ack status", out[base + 4], 5);
        check("slow data n", out[base + 6 + 3], 2);
        check("slow word0", out[base + 6 + 4], 8'h04);  check("slow word1", out[base + 6 + 11], 8'h05);
        checkSum(base + 6, base + 18, "slow data");
        slow = 0;

        if (errors == 0) $display("PASS: HostResponder testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #5000000; $display("TIMEOUT"); $finish; end
endmodule
