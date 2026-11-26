// HostUartRx at real 27 MHz / 115200 timing: back-to-back bytes, transmitters
// 3 % slow and 3 % fast, a bad stop bit, a break, and a glitch on the idle line.
`timescale 1ns/1ps
`default_nettype none

module HostUartRxTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    localparam real BIT_NS = 8680.5556;   // 115200 baud

    logic       clk = 0;
    always #18.5185 clk = ~clk;           // 27 MHz
    logic       rstN = 0;
    logic       rx = 1;
    logic [7:0] data;
    logic       valid, frameError;

    HostUartRx dut (.clk(clk), .rstN(rstN), .rx(rx), .data(data), .valid(valid), .frameError(frameError));

    logic [7:0] got [0:63];
    integer gotCount = 0, errCount = 0;
    always @(posedge clk) begin
        if (valid) begin got[gotCount] <= data; gotCount <= gotCount + 1; end
        if (frameError) errCount <= errCount + 1;
    end

    task sendFrame(input logic [7:0] b, input real bitNs, input logic stopLevel);
        integer k;
        begin
            rx = 0; #(bitNs);
            for (k = 0; k < 8; k = k + 1) begin rx = b[k]; #(bitNs); end
            rx = stopLevel; #(bitNs);
            rx = 1;
        end
    endtask

    task sendByte(input logic [7:0] b, input real bitNs);
        sendFrame(b, bitNs, 1'b1);
    endtask

    integer n, base;
    initial begin
        repeat (5) @(posedge clk);
        rstN = 1;
        #(BIT_NS * 2);

        // exact baud, no gaps between frames
        base = gotCount;
        sendByte(8'h00, BIT_NS); sendByte(8'hFF, BIT_NS); sendByte(8'h55, BIT_NS);
        sendByte(8'hAA, BIT_NS); sendByte(8'h3C, BIT_NS); sendByte(8'h81, BIT_NS);
        #(BIT_NS * 3);
        check("back-to-back count", gotCount - base, 6);
        check("byte 0", got[base + 0], 8'h00);  check("byte 1", got[base + 1], 8'hFF);
        check("byte 2", got[base + 2], 8'h55);  check("byte 3", got[base + 3], 8'hAA);
        check("byte 4", got[base + 4], 8'h3C);  check("byte 5", got[base + 5], 8'h81);

        // transmitter 3 % slow, then 3 % fast
        base = gotCount;
        sendByte(8'hA5, BIT_NS * 1.03); sendByte(8'h5A, BIT_NS * 1.03);
        sendByte(8'h0F, BIT_NS * 0.97); sendByte(8'hF0, BIT_NS * 0.97);
        #(BIT_NS * 3);
        check("tolerance count", gotCount - base, 4);
        check("slow 0", got[base + 0], 8'hA5);  check("slow 1", got[base + 1], 8'h5A);
        check("fast 0", got[base + 2], 8'h0F);  check("fast 1", got[base + 3], 8'hF0);

        // bad stop bit: one frame error, no byte, then the next byte is fine
        base = gotCount;  n = errCount;
        sendFrame(8'h77, BIT_NS, 1'b0);
        #(BIT_NS * 3);
        check("stop error count", errCount - n, 1);
        check("stop error no byte", gotCount - base, 0);
        sendByte(8'h42, BIT_NS);
        #(BIT_NS * 3);
        check("after stop error", got[base], 8'h42);

        // break: line low for 20 bit times is one error, not a stream of bytes
        base = gotCount;  n = errCount;
        rx = 0; #(BIT_NS * 20); rx = 1;
        #(BIT_NS * 3);
        check("break error count", errCount - n, 1);
        check("break no bytes", gotCount - base, 0);
        sendByte(8'h99, BIT_NS);
        #(BIT_NS * 3);
        check("after break", got[base], 8'h99);

        // a quarter-bit glitch on the idle line is ignored
        base = gotCount;  n = errCount;
        rx = 0; #(BIT_NS * 0.25); rx = 1;
        #(BIT_NS * 12);
        check("glitch no byte", gotCount - base, 0);
        check("glitch no error", errCount - n, 0);
        sendByte(8'hC3, BIT_NS);
        #(BIT_NS * 3);
        check("after glitch", got[base], 8'hC3);

        if (errors == 0) $display("PASS: HostUartRx testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #50000000; $display("TIMEOUT"); $finish; end
endmodule
