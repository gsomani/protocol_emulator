// PioLoadCore end to end at real timing (27 MHz clock, 115200 baud), nothing
// but the serial lines: frames made by Tools/PioLoad.py and Tools/PioSpi.py
// (Build/Frames/*.hex) go in bit by bit on uartRx, and the acknowledgements and
// data frames coming out of uartTx are decoded here. The loaded SPI master
// programs run against SpiSlaveModel.
//   data before any program         -> status 5 (engine not running)
//   load SpiCpha0, 4-byte transfer  -> mode 0, all bytes both ways
//   load SpiCpha1 over it, transfer -> mode 1
//   corrupted load frame            -> status 1, engine stopped, data refused
//   bad type / bad length           -> statuses 2 and 3
//   slow program, 8 words then 4    -> status 6 (TX FIFO full)
//   SpiCpha0 again                  -> works after all that
`timescale 1ns/1ps
`default_nettype none

module PioLoadTb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    localparam real BIT_NS = 8680.5556;   // 115200 baud

    logic clk = 0;
    always #18.5185 clk = ~clk;           // 27 MHz
    logic rstN = 0;
    logic uartRx = 1, uartTx;
    logic run, frameOk, frameError, uartFrameError, byteValid;
    logic [31:0] pinsOut, pinsDir;

    // chip select per slave (testbench signal); pads: MOSI 0, SCK 1, MISO 2
    logic [1:0]  csN = 2'b11;
    logic        mosi, sck, miso;
    logic [1:0]  misoW;
    assign mosi = pinsDir[0] & pinsOut[0];
    assign sck  = pinsDir[1] & pinsOut[1];
    assign miso = csN[0] ? misoW[1] : misoW[0];

    PioLoadCore core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pinsIn({29'd0, miso, sck, mosi}), .pinsOut(pinsOut), .pinsDir(pinsDir), .padOeInvert(),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    logic [31:0] slaveTx = 32'h5AC30F81;
    logic [31:0] slaveRx0, slaveRx1;
    SpiSlaveModel #(.CPHA(0)) slave0 (.csN(csN[0]), .sck(sck), .mosi(mosi), .miso(misoW[0]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx0));
    SpiSlaveModel #(.CPHA(1)) slave1 (.csN(csN[1]), .sck(sck), .mosi(mosi), .miso(misoW[1]),
                                      .txBytes(slaveTx), .rxBytes(slaveRx1));

    // ------------------------------------------------------------ what the FPGA sends back
    logic [7:0] respByte;
    logic       respValid, respErr;
    logic [7:0] resp [0:511];
    integer respCount = 0, rp = 0, uartErrCount = 0;
    HostUartRx monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .data(respByte), .valid(respValid), .frameError(respErr));
    always @(posedge clk) begin
        if (respValid) begin resp[respCount] <= respByte; respCount <= respCount + 1; end
        if (respErr || uartFrameError) uartErrCount <= uartErrCount + 1;
    end

    task waitBytes(input integer n);
        integer t;
        begin
            t = 0;
            while (respCount < rp + n && t < 3000000) begin @(posedge clk); t = t + 1; end
        end
    endtask

    task expectAck(input [2:0] st, input [255:0] name);
        logic [7:0] s;
        begin
            waitBytes(6);
            check({name, " ack magic"}, {resp[rp], resp[rp + 1]}, 16'hA55A);
            check({name, " ack type"}, {resp[rp + 2], resp[rp + 3]}, 16'h8101);
            check({name, " ack status"}, resp[rp + 4], st);
            s = resp[rp + 2] + resp[rp + 3] + resp[rp + 4] + resp[rp + 5];
            check({name, " ack checksum"}, s, 8'd0);
            rp = rp + 6;
        end
    endtask

    logic [31:0] words [0:15];
    integer wordCount;
    task collectWords(input integer want, input [255:0] name);
        integer k, n, i;
        logic [7:0] s;
        begin
            wordCount = 0;
            while (wordCount < want) begin
                waitBytes(4);
                n = resp[rp + 3];
                check({name, " data type"}, resp[rp + 2], 8'h82);
                waitBytes(5 + 4 * n);
                s = 8'd0;
                for (i = 2; i < 4 + 4 * n + 1; i = i + 1) s = s + resp[rp + i];
                check({name, " data checksum"}, s, 8'd0);
                for (k = 0; k < n; k = k + 1) begin
                    words[wordCount] = {resp[rp + 7 + 4 * k], resp[rp + 6 + 4 * k], resp[rp + 5 + 4 * k], resp[rp + 4 + 4 * k]};
                    wordCount = wordCount + 1;
                end
                rp = rp + 5 + 4 * n;
            end
        end
    endtask

    // ------------------------------------------------------------ frames from the Python tools
    // slot: 0 load SpiCpha0, 1 load SpiCpha1, 2 load slow SpiCpha0, 3..5 four-byte transfers, 6 eight words, 7 four words
    logic [7:0] frames [0:1023];
    integer frameBytes [0:7];
    integer fd, nextByte, slotIdx;
    task readSlot(input integer slot);
        begin
            frameBytes[slot] = 0;
            case (slot)
                0: fd = $fopen("Build/Frames/SpiCpha0.hex", "r");
                1: fd = $fopen("Build/Frames/SpiCpha1.hex", "r");
                2: fd = $fopen("Build/Frames/SpiSlow.hex", "r");
                3: fd = $fopen("Build/Frames/DataA.hex", "r");
                4: fd = $fopen("Build/Frames/DataB.hex", "r");
                5: fd = $fopen("Build/Frames/DataC.hex", "r");
                6: fd = $fopen("Build/Frames/DataEight.hex", "r");
                default: fd = $fopen("Build/Frames/DataFour.hex", "r");
            endcase
            while ($fscanf(fd, "%h", nextByte) == 1) begin
                frames[slot * 128 + frameBytes[slot]] = nextByte[7:0];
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

    task sendSlot(input integer slot, input integer corruptIdx);
        integer i;
        logic [7:0] b;
        begin
            for (i = 0; i < frameBytes[slot]; i = i + 1) begin
                b = frames[slot * 128 + i];
                if (i == corruptIdx) b = b ^ 8'h40;
                sendUartByte(b);
            end
        end
    endtask

    // four SPI bytes: send the data frame, expect ack 0, then the four words back
    task transfer(input integer mode, input integer slot, input [31:0] txWord, input [255:0] name);
        integer k;
        begin
            csN = mode ? 2'b01 : 2'b10;
            sendSlot(slot, -1);
            expectAck(3'd0, name);
            collectWords(4, name);
            repeat (40) @(posedge clk);
            csN = 2'b11;
            for (k = 0; k < 4; k = k + 1)
                check({name, " miso byte"}, words[k], {24'd0, slaveTx[31 - 8 * k -: 8]});
            check({name, " mosi bytes"}, mode ? slaveRx1 : slaveRx0, txWord);
            check({name, " sck idle"}, sck, 0);
        end
    endtask

    initial begin
        for (slotIdx = 0; slotIdx < 8; slotIdx = slotIdx + 1) readSlot(slotIdx);
        repeat (5) @(posedge clk);
        rstN = 1;
        repeat (10) @(posedge clk);
        check("frames read", (frameBytes[0] > 20) && (frameBytes[3] == 21) && (frameBytes[6] == 37), 1);
        check("uart idles high", uartTx, 1);
        check("idle run", run, 0);

        sendSlot(3, -1);  expectAck(3'd5, "no program");

        sendSlot(0, -1);  expectAck(3'd0, "load 0");
        check("load 0 run", run, 1);
        transfer(0, 3, 32'hA53CFF00, "mode0");

        sendSlot(1, -1);  expectAck(3'd0, "load 1");          // over the running program
        check("load 1 run", run, 1);
        transfer(1, 4, 32'h12345678, "mode1");

        sendSlot(0, frameBytes[0] - 3);  expectAck(3'd1, "corrupt load");
        check("corrupt run", run, 0);
        sendSlot(3, -1);  expectAck(3'd5, "after corrupt");

        sendUartByte(8'hA5);  sendUartByte(8'h5A);  sendUartByte(8'h7F);  expectAck(3'd2, "bad type");
        sendUartByte(8'hA5);  sendUartByte(8'h5A);  sendUartByte(8'h02);  sendUartByte(8'h09);
        expectAck(3'd3, "bad length");

        sendSlot(2, -1);  expectAck(3'd0, "load slow");       // 12000-clock bits: the FIFO stays full
        sendSlot(6, -1);  expectAck(3'd0, "eight words");
        sendSlot(7, -1);  expectAck(3'd6, "fifo full");

        sendSlot(0, -1);  expectAck(3'd0, "reload");
        transfer(0, 5, 32'hDEADBEEF, "mode0 again");

        check("no stray response bytes", respCount, rp);
        check("uart errors", uartErrCount, 0);

        if (errors == 0) $display("PASS: PioLoadCore testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #2000000000; $display("TIMEOUT"); $finish; end
endmodule
