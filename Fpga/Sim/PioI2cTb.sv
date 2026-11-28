// I2C through PioLoadCore at real timing (27 MHz clock, 115200 baud): the I2c
// program and the transactions come from Tools/PioLoad.py and Tools/PioI2c.py
// (Build/Frames/I2c*.hex) and go in bit by bit on uartRx; the acknowledgements and
// RX data frames come out of uartTx. The pads are PioPads with inverted output
// enables on an open-drain bus (tri1 pull-ups) shared by two I2cSlaveModels:
// 0x50 plain, 0x51 stretching the clock.
//   write 0x50 [10 AB CD]       -> registers 0x10, 0x11 hold AB CD, every byte echoes
//   write 0x50 [10], repeated start, read 3 -> AB CD and the untouched register 0x12
//   probe 0x52 (nobody home)    -> the address byte echoes, then the program halts (NAK, IRQ 0);
//                                  the end marker that closes every transaction never arrives
//   load the program again      -> the bus is released and works again
//   write/read 0x51 [20 77], 2  -> the same with clock stretching
`timescale 1ns/1ps
`default_nettype none

module PioI2cTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    localparam real BIT_NS = 8680.5556;   // 115200 baud

    logic clk = 0;
    always #18.5185 clk = ~clk;           // 27 MHz
    logic rstN = 0;
    logic uartRx = 1, uartTx;
    logic run, frameOk, frameError, uartFrameError, byteValid;
    logic [31:0] pinsIn, pinsOut, pinsDir;
    logic [7:0]  padOeInvert;

    tri1 [1:0] bus;                       // bus[0] = SDA, bus[1] = SCL
    PioPads #(.N_PADS(2)) pads (
        .pad(bus), .oeInvert(padOeInvert[1:0]), .pinsOut(pinsOut), .pinsDir(pinsDir), .pinsIn(pinsIn));

    PioLoadCore core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pinsIn(pinsIn), .pinsOut(pinsOut), .pinsDir(pinsDir), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    I2cSlaveModel #(.ADDR(7'h50), .STRETCH_NS(0))    slaveA (.sda(bus[0]), .scl(bus[1]));
    I2cSlaveModel #(.ADDR(7'h51), .STRETCH_NS(4000)) slaveB (.sda(bus[0]), .scl(bus[1]));

    // ------------------------------------------------------------ what the FPGA sends back
    logic [7:0] respByte;
    logic       respValid, respErr;
    logic [7:0] resp [0:1023];
    integer respCount = 0, rp = 0, uartErrCount = 0;
    HostUartRx monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respByte), .valid(respValid), .frameError(respErr));
    always @(posedge clk) begin
        if (respValid) begin resp[respCount] <= respByte; respCount <= respCount + 1; end
        if (respErr || uartFrameError) uartErrCount <= uartErrCount + 1;
    end

    // frames are taken apart in arrival order: acknowledgements and RX words are queued
    logic [2:0]  ackQ [0:63];
    logic [31:0] wordQ [0:63];
    integer ackHead = 0, ackTail = 0, wordHead = 0, wordTail = 0;
    logic   gaveUp = 1'b0;             // a frame never arrived: stop waiting for the rest

    task waitBytes(input integer n);
        integer t;
        begin
            t = 0;
            while (respCount < rp + n && t < 4000000) begin @(posedge clk); t = t + 1; end
        end
    endtask

    // take the next complete frame from the FPGA (blocks, with a timeout)
    task getFrame;
        integer k, n;
        begin
            waitBytes(4);
            if (respCount < rp + 4) begin
                errors = errors + 1;  $display("FAIL: no frame from the FPGA");  gaveUp = 1'b1;
            end else if (resp[rp + 2] == 8'h81) begin
                waitBytes(6);
                ackQ[ackTail % 64] = resp[rp + 4][2:0];  ackTail = ackTail + 1;
                rp = rp + 6;
            end else begin
                n = resp[rp + 3];
                waitBytes(5 + 4 * n);
                for (k = 0; k < n; k = k + 1) begin
                    wordQ[wordTail % 64] = {resp[rp + 7 + 4 * k], resp[rp + 6 + 4 * k], resp[rp + 5 + 4 * k], resp[rp + 4 + 4 * k]};
                    wordTail = wordTail + 1;
                end
                rp = rp + 5 + 4 * n;
            end
        end
    endtask

    task expectAck(input [2:0] st, input [255:0] name);
        begin
            while (ackHead == ackTail && !gaveUp) getFrame;
            if (!gaveUp) begin
                check({name, " ack status"}, ackQ[ackHead % 64], st);
                ackHead = ackHead + 1;
            end
        end
    endtask

    // the next RX word, low byte
    logic [7:0] gotByte;
    task nextByte(input [255:0] name);
        begin
            while (wordHead == wordTail && !gaveUp) getFrame;
            if (gaveUp) gotByte = 8'hxx;
            else begin
                check({name, " word high bits"}, wordQ[wordHead % 64][31:8], 24'd0);
                gotByte = wordQ[wordHead % 64][7:0];
                wordHead = wordHead + 1;
            end
        end
    endtask

    task expectByte(input [7:0] want, input [255:0] name);
        begin
            nextByte(name);
            check(name, gotByte, want);
        end
    endtask

    // ------------------------------------------------------------ frames from the Python tools
    logic [7:0] frames [0:13 * 128 - 1];
    integer frameBytes [0:12];
    integer fd, nextFileByte, slotIdx;
    task readSlot(input integer slot);
        begin
            frameBytes[slot] = 0;
            case (slot)
                0:  fd = $fopen("Build/Frames/I2cLoad.hex", "r");
                1:  fd = $fopen("Build/Frames/I2cW50_0.hex", "r");
                2:  fd = $fopen("Build/Frames/I2cW50_1.hex", "r");
                3:  fd = $fopen("Build/Frames/I2cR50_0.hex", "r");
                4:  fd = $fopen("Build/Frames/I2cR50_1.hex", "r");
                5:  fd = $fopen("Build/Frames/I2cR50_2.hex", "r");
                6:  fd = $fopen("Build/Frames/I2cP52_0.hex", "r");
                7:  fd = $fopen("Build/Frames/I2cP52_1.hex", "r");
                8:  fd = $fopen("Build/Frames/I2cW51_0.hex", "r");
                9:  fd = $fopen("Build/Frames/I2cW51_1.hex", "r");
                10: fd = $fopen("Build/Frames/I2cR51_0.hex", "r");
                11: fd = $fopen("Build/Frames/I2cR51_1.hex", "r");
                default: fd = $fopen("Build/Frames/I2cR51_2.hex", "r");
            endcase
            while ($fscanf(fd, "%h", nextFileByte) == 1) begin
                frames[slot * 128 + frameBytes[slot]] = nextFileByte[7:0];
                frameBytes[slot] = frameBytes[slot] + 1;
            end
            $fclose(fd);
        end
    endtask

    task sendUartByte(input logic [7:0] b);
        integer k;
        begin
            uartRx = 0; #(BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin uartRx = b[k]; #(BIT_NS); end
            uartRx = 1; #(BIT_NS);
        end
    endtask

    // send a frame and wait for its acknowledgement (stop-and-wait)
    task sendSlot(input integer slot, input [255:0] name);
        integer i;
        begin
            for (i = 0; i < frameBytes[slot]; i = i + 1) sendUartByte(frames[slot * 128 + i]);
            expectAck(3'd0, name);
        end
    endtask

    task busIdle(input [255:0] name);
        begin
            repeat (20) @(posedge clk);
            check({name, " SDA released"}, bus[0], 1);  check({name, " SCL released"}, bus[1], 1);
        end
    endtask

    initial begin
        for (slotIdx = 0; slotIdx < 13; slotIdx = slotIdx + 1) readSlot(slotIdx);
        repeat (5) @(posedge clk);
        rstN = 1;
        repeat (10) @(posedge clk);
        check("frames read", (frameBytes[0] == 69) && (frameBytes[1] == 37) && (frameBytes[2] == 29), 1);
        check("idle bus", {bus[1], bus[0]}, 2'b11);

        sendSlot(0, "load");
        check("run", run, 1);
        check("oe invert", padOeInvert[1:0], 2'b11);
        busIdle("after load");

        // write 0x50: [10 AB CD]
        sendSlot(1, "w50 a");  sendSlot(2, "w50 b");
        expectByte(8'hA0, "w50 addr echo");  expectByte(8'h10, "w50 reg echo");
        expectByte(8'hAB, "w50 data1 echo");  expectByte(8'hCD, "w50 data2 echo");  expectByte(8'h00, "w50 end marker");
        busIdle("after w50");
        check("reg 10", slaveA.mem[16], 8'hAB);  check("reg 11", slaveA.mem[17], 8'hCD);
        check("reg 12 untouched", slaveA.mem[18], 8'h81);
        check("slave A starts", slaveA.startCount, 1);  check("slave A stops", slaveA.stopCount, 1);

        // write the pointer, repeated start, read 3
        sendSlot(3, "r50 a");  sendSlot(4, "r50 b");  sendSlot(5, "r50 c");
        expectByte(8'hA0, "r50 addr echo");  expectByte(8'h10, "r50 reg echo");
        expectByte(8'hA1, "r50 read addr echo");
        expectByte(8'hAB, "r50 byte 0");  expectByte(8'hCD, "r50 byte 1");  expectByte(8'h81, "r50 byte 2");
        expectByte(8'h00, "r50 end marker");
        busIdle("after r50");
        check("slave A repeated start", slaveA.repStartCount, 1);
        check("slave A stops 2", slaveA.stopCount, 2);
        check("slave A master NAK ends the read", slaveA.nakCount, 1);

        // nobody at 0x52: the address byte echoes, the program halts on the NAK and the end marker never comes
        sendSlot(6, "p52 a");  sendSlot(7, "p52 b");
        expectByte(8'hA4, "p52 addr echo");
        repeat (400000) @(posedge clk);
        check("p52 no more words", wordHead, wordTail);
        check("p52 engine halted, no stop sent", slaveA.stopCount, 2);
        check("p52 still running", run, 1);
        check("p52 SCL held low", bus[1], 0);

        // load again: both lines are released, the program works again
        sendSlot(0, "reload");
        busIdle("after reload");

        // 0x51 stretches the clock after every byte
        sendSlot(8, "w51 a");  sendSlot(9, "w51 b");
        expectByte(8'hA2, "w51 addr echo");  expectByte(8'h20, "w51 reg echo");  expectByte(8'h77, "w51 data echo");  expectByte(8'h00, "w51 end marker");
        busIdle("after w51");
        check("slave B reg 20", slaveB.mem[32], 8'h77);

        sendSlot(10, "r51 a");  sendSlot(11, "r51 b");  sendSlot(12, "r51 c");
        expectByte(8'hA2, "r51 addr echo");  expectByte(8'h20, "r51 reg echo");
        expectByte(8'hA3, "r51 read addr echo");
        expectByte(8'h77, "r51 byte 0");  expectByte(8'hEA, "r51 byte 1");  expectByte(8'h00, "r51 end marker");
        busIdle("after r51");

        // bus timing: the delay of 7 on start / stop instructions holds each state 8 PIO cycles (0.59 us here)
        check("start hold A >= 500 ns", slaveA.minStartHold >= 500.0, 1);
        check("stop setup A >= 500 ns", slaveA.minStopSetup >= 500.0, 1);
        check("start hold B >= 500 ns", slaveB.minStartHold >= 500.0, 1);
        check("stop setup B >= 500 ns", slaveB.minStopSetup >= 500.0, 1);

        repeat (1000) @(posedge clk);
        check("no stray RX words", wordHead, wordTail);
        check("no stray frames", respCount, rp);
        check("uart errors", uartErrCount, 0);

        if (errors == 0) $display("PASS: PioI2c testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end
endmodule
