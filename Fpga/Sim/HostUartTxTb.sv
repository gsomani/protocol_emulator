// HostUartTx at 27 MHz / 115200: every bit lasts 234 clocks with the right
// start, data (LSB first) and stop levels, ready is low while a byte is on the
// wire, and back-to-back bytes are accepted as soon as ready returns.
`timescale 1ns/1ps
`default_nettype none

module HostUartTxTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    logic clk = 0;
    always #18.5185 clk = ~clk;
    logic rstN = 0;
    logic [7:0] data = 0;
    logic valid = 0, ready, tx;

    ByteStreamIf bytes ();
    assign bytes.data  = data;
    assign bytes.valid = valid;
    assign ready       = bytes.ready;
    HostUartTx dut (.clk(clk), .rstN(rstN), .bytes(bytes), .tx(tx));

    // an independent receiver
    logic [7:0] got [0:15];
    integer gotCount = 0;
    ByteStreamIf mon ();
    logic        monErr;
    HostUartRx rxMon2 (.clk(clk), .rstN(rstN), .rx(tx), .bytes(mon), .frameError(monErr));
    integer errCount = 0;
    always @(posedge clk) begin
        if (mon.valid) begin got[gotCount] <= mon.data; gotCount <= gotCount + 1; end
        if (monErr) errCount <= errCount + 1;
    end

    // send one byte: hold valid until a clock edge at which ready was high (the byte is taken then)
    task sendByte(input logic [7:0] b);
        begin
            data <= b;  valid <= 1;  @(posedge clk);
            while (!ready) @(posedge clk);
            valid <= 0;
        end
    endtask

    // measure the waveform of one byte: low start bit, 8 data bits, high stop bit
    integer k, edgeClks;
    logic [7:0] wave;
    task checkWave(input logic [7:0] b);
        begin
            sendByte(b);
            repeat (3) @(posedge clk);
            check("start bit low", tx, 0);
            repeat (234) @(posedge clk);
            for (k = 0; k < 8; k = k + 1) begin
                wave[k] = tx;
                repeat (234) @(posedge clk);
            end
            check("stop bit high", tx, 1);
            check("waveform byte", wave, b);
        end
    endtask

    integer base, n;
    initial begin
        repeat (5) @(posedge clk);
        rstN = 1;
        repeat (5) @(posedge clk);
        check("idle high", tx, 1);
        check("ready when idle", ready, 1);

        checkWave(8'h5A);
        checkWave(8'hA5);
        repeat (300) @(posedge clk);

        // ready is low for the byte time
        data <= 8'h00;  valid <= 1;  @(posedge clk);  valid <= 0;
        repeat (2) @(posedge clk);
        check("busy during byte", ready, 0);
        repeat (234 * 10) @(posedge clk);
        check("ready after byte", ready, 1);

        // back-to-back bytes, decoded by an independent receiver
        base = gotCount;
        sendByte(8'h00); sendByte(8'hFF); sendByte(8'h55); sendByte(8'hAA); sendByte(8'h3C); sendByte(8'hC3);
        repeat (234 * 12) @(posedge clk);
        check("received count", gotCount - base, 6);
        check("rx 0", got[base + 0], 8'h00);  check("rx 1", got[base + 1], 8'hFF);
        check("rx 2", got[base + 2], 8'h55);  check("rx 3", got[base + 3], 8'hAA);
        check("rx 4", got[base + 4], 8'h3C);  check("rx 5", got[base + 5], 8'hC3);
        check("receiver errors", errCount, 0);

        if (errors == 0) $display("PASS: HostUartTx testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #50000000; $display("TIMEOUT"); $finish; end
endmodule
