// The board top level PioLoadTop with a MOSI -> MISO jumper (the hardware T7
// loopback): load SpiCpha0 over the serial line, send eight bytes, and they come
// back unchanged through the SPI pins. Also checks the pad cells (a released
// pin floats high through the pull-up) and the status LEDs.
`timescale 1ns/1ps
`default_nettype none

module PioLoadTopTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    localparam real BIT_NS = 8680.5556;

    logic clk = 0;
    always #18.5185 clk = ~clk;
    logic keyRstN = 0, uartRx = 1, uartTx;
    tri1  [4:0] pad;                        // weak pull-up on every pad, like PULL_MODE=UP
    logic [3:0] ledN;

    assign pad[2] = pad[0];                 // jumper: MOSI to MISO

    PioLoadTop #(.LED_STRETCH_BITS(12)) dut (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx), .pad(pad), .ledN(ledN));

    logic [7:0] respByte;
    logic       respValid;
    logic [7:0] resp [0:127];
    integer respCount = 0;
    HostUartRx monitor (.clk(clk), .rstN(keyRstN), .rx(uartTx), .data(respByte), .valid(respValid), .frameError());
    always @(posedge clk) if (respValid) begin resp[respCount] <= respByte; respCount <= respCount + 1; end

    logic [7:0] loadFrame [0:127], dataFrame [0:127];
    integer loadLen, dataLen, fd, nextByte;
    initial begin
        loadLen = 0;  fd = $fopen("Build/Frames/SpiCpha0.hex", "r");
        while ($fscanf(fd, "%h", nextByte) == 1) begin loadFrame[loadLen] = nextByte[7:0]; loadLen = loadLen + 1; end
        $fclose(fd);
        dataLen = 0;  fd = $fopen("Build/Frames/DataEight.hex", "r");
        while ($fscanf(fd, "%h", nextByte) == 1) begin dataFrame[dataLen] = nextByte[7:0]; dataLen = dataLen + 1; end
        $fclose(fd);
    end

    task sendUartByte(input logic [7:0] b);
        integer k;
        begin
            uartRx = 0; #(BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin uartRx = b[k]; #(BIT_NS); end
            uartRx = 1; #(BIT_NS);
        end
    endtask

    task waitBytes(input integer n);
        integer t;
        begin t = 0; while (respCount < n && t < 3000000) begin @(posedge clk); t = t + 1; end end
    endtask

    integer i, k, words;
    initial begin
        repeat (5) @(posedge clk);
        keyRstN = 1;
        repeat (40) @(posedge clk);
        check("led run off", ledN[0], 1);
        check("released pin floats high", pad[3], 1);

        for (i = 0; i < loadLen; i = i + 1) sendUartByte(loadFrame[i]);
        waitBytes(6);
        check("load ack status", resp[4], 0);
        check("led run on", ledN[0], 0);
        check("led rejected off", ledN[1], 1);
        check("led activity on", ledN[3], 0);

        for (i = 0; i < dataLen; i = i + 1) sendUartByte(dataFrame[i]);
        waitBytes(12);
        check("data ack status", resp[10], 0);
        // words come back in one or more frames after the ack
        words = 0;  i = 12;
        while (words < 8) begin
            waitBytes(i + 4);
            waitBytes(i + 5 + 4 * resp[i + 3]);
            for (k = 0; k < resp[i + 3]; k = k + 1) begin
                check("loopback byte", {resp[i + 7 + 4 * k], resp[i + 6 + 4 * k], resp[i + 5 + 4 * k], resp[i + 4 + 4 * k]}, words + 1);
                words = words + 1;
            end
            i = i + 5 + 4 * resp[i + 3];
        end

        // a corrupted frame lights the rejected LED until the next good load
        for (i = 0; i < loadLen; i = i + 1) sendUartByte(i == loadLen - 2 ? loadFrame[i] ^ 8'h08 : loadFrame[i]);
        waitBytes(i + 1);
        repeat (200) @(posedge clk);
        check("led rejected on", ledN[1], 0);
        check("led run off after reject", ledN[0], 1);
        for (i = 0; i < loadLen; i = i + 1) sendUartByte(loadFrame[i]);
        repeat (400) @(posedge clk);
        check("led rejected cleared", ledN[1], 1);
        check("led run back", ledN[0], 0);
        check("led uart error off", ledN[2], 1);

        if (errors == 0) $display("PASS: PioLoadTop testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #2000000000; $display("TIMEOUT"); $finish; end
endmodule
