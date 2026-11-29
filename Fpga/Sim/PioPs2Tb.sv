// PS/2 host through PioLoadCore at real timing (27 MHz clock, 115200 baud): the Ps2
// program and the bytes to send come from Tools/PioLoad.py and Tools/PioPs2.py
// (Build/Frames/Ps2*.hex) and go in bit by bit on uartRx; acknowledgements and RX data
// frames come out of uartTx. CLK and DATA are PioPads with inverted output enables on
// an open-drain bus (tri1 pull-ups) shared with a Ps2DeviceModel keyboard.
//   load                  -> both lines released and idle
//   send FF               -> the host's clock inhibit, start bit, 8 data bits, parity and stop bit
//                            arrive intact and are acknowledged; the keyboard answers FA AA
//   send ED, then 02      -> FA, FA (the keyboard's LED command takes a second byte)
//   send EE               -> EE
//   send F2               -> FA AB 83
//   send F4               -> FA, then the scan codes 1C F0 1C E0 75 E0 F0 75
//   send 55 with bad parity -> FE (the keyboard asks for a resend)
// Every word from the engine is a device frame (bits 31:21) or the 0xFFFFFFFF marker
// that closes a send; frames are checked for start, parity and stop bits.
`timescale 1ns/1ps
`default_nettype none

module PioPs2Tb;
    logic [31:0] errors = 0;
    `include "TbCheck.svh"

    localparam real BIT_NS = 8680.5556;   // 115200 baud

    logic clk = 0;
    always #18.5185 clk = ~clk;           // 27 MHz
    logic rstN = 0;
    logic uartRx = 1, uartTx;
    logic run, frameOk, frameError, uartFrameError, byteValid;
    PioPinsIf    pins ();
    logic [7:0]  padOeInvert;

    tri1 [1:0] bus;                       // bus[0] = CLK, bus[1] = DATA
    PioPads #(.N_PADS(2)) pads (
        .pad(bus), .enable(run), .oeInvert(padOeInvert[1:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

    PioLoadCore core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    Ps2DeviceModel keyboard (.clk(bus[0]), .data(bus[1]));

    // ------------------------------------------------------------ what the FPGA sends back
    ByteStreamIf respBytes ();
    logic        respErr;
    logic [7:0] resp [0:1023];
    integer respCount = 0, rp = 0, uartErrCount = 0;
    HostUartRx monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .bytes(respBytes), .frameError(respErr));
    always @(posedge clk) begin
        if (respBytes.valid) begin resp[respCount] <= respBytes.data; respCount <= respCount + 1; end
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
            while (respCount < rp + n && t < 6000000) begin @(posedge clk); t = t + 1; end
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

    logic [31:0] gotWord;
    task nextWord;
        begin
            while (wordHead == wordTail && !gaveUp) getFrame;
            if (gaveUp) gotWord = 32'hxxxxxxxx;
            else begin gotWord = wordQ[wordHead % 64]; wordHead = wordHead + 1; end
        end
    endtask

    // the marker that ends a send
    task expectDone(input [255:0] name);
        begin nextWord; check({name, " send done"}, gotWord, 32'hFFFFFFFF); end
    endtask

    // a frame from the keyboard: start 0, data, odd parity, stop 1 in bits 31:21
    logic [10:0] fbits;
    task expectKey(input [7:0] want, input [255:0] name);
        begin
            nextWord;
            fbits = gotWord[31:21];
            check({name, " start bit"}, fbits[0], 0);
            check({name, " byte"}, fbits[8:1], want);
            check({name, " parity"}, ^fbits[9:1], 1);          // data + parity bit: odd number of ones
            check({name, " stop bit"}, fbits[10], 1);
            check({name, " low bits clear"}, gotWord[20:0], 0);
        end
    endtask

    // ------------------------------------------------------------ frames from the Python tools
    logic [7:0] frames [0:8 * 128 - 1];
    integer frameBytes [0:7];
    integer fd, nextFileByte, slotIdx;
    task readSlot(input integer slot);
        begin
            frameBytes[slot] = 0;
            case (slot)
                0:  fd = $fopen("Build/Frames/Ps2Load.hex", "r");
                1:  fd = $fopen("Build/Frames/Ps2Tx_FF.hex", "r");
                2:  fd = $fopen("Build/Frames/Ps2Tx_ED.hex", "r");
                3:  fd = $fopen("Build/Frames/Ps2Tx_02.hex", "r");
                4:  fd = $fopen("Build/Frames/Ps2Tx_EE.hex", "r");
                5:  fd = $fopen("Build/Frames/Ps2Tx_F2.hex", "r");
                6:  fd = $fopen("Build/Frames/Ps2Tx_F4.hex", "r");
                default: fd = $fopen("Build/Frames/Ps2Tx_55Bad.hex", "r");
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
            check({name, " CLK released"}, bus[0], 1);  check({name, " DATA released"}, bus[1], 1);
        end
    endtask

    initial begin
        for (slotIdx = 0; slotIdx < 8; slotIdx = slotIdx + 1) readSlot(slotIdx);
        repeat (5) @(posedge clk);
        rstN = 1;
        repeat (10) @(posedge clk);
        check("frames read", (frameBytes[0] > 60) && (frameBytes[1] == 9) && (frameBytes[7] == 9), 1);
        check("idle bus", {bus[1], bus[0]}, 2'b11);

        sendSlot(0, "load");
        check("run", run, 1);
        check("oe invert", padOeInvert[1:0], 2'b11);
        busIdle("after load");

        // reset: FF -> FA AA
        sendSlot(1, "ff");
        expectDone("ff");
        expectKey(8'hFA, "ff ack");  expectKey(8'hAA, "ff self-test");
        check("keyboard got FF", keyboard.rxBytes[0], 8'hFF);
        check("keyboard parity errors", keyboard.parityErrCount, 0);
        busIdle("after ff");

        // set LEDs: ED -> FA, 02 -> FA
        sendSlot(2, "ed");
        expectDone("ed");  expectKey(8'hFA, "ed ack");
        sendSlot(3, "led byte");
        expectDone("led byte");  expectKey(8'hFA, "led ack");
        check("keyboard got ED", keyboard.rxBytes[1], 8'hED);
        check("keyboard got 02", keyboard.rxBytes[2], 8'h02);

        // echo
        sendSlot(4, "ee");
        expectDone("ee");  expectKey(8'hEE, "echo");

        // identify
        sendSlot(5, "f2");
        expectDone("f2");  expectKey(8'hFA, "id ack");  expectKey(8'hAB, "id 1");  expectKey(8'h83, "id 2");

        // enable reporting: FA, then scan codes
        sendSlot(6, "f4");
        expectDone("f4");  expectKey(8'hFA, "enable ack");
        expectKey(8'h1C, "key A make");  expectKey(8'hF0, "break prefix");  expectKey(8'h1C, "key A break");
        expectKey(8'hE0, "ext prefix");  expectKey(8'h75, "up make");
        expectKey(8'hE0, "ext prefix 2");  expectKey(8'hF0, "break prefix 2");  expectKey(8'h75, "up break");
        busIdle("after f4");

        // wrong parity: the keyboard asks for a resend
        sendSlot(7, "bad parity");
        expectDone("bad parity");  expectKey(8'hFE, "resend request");
        check("keyboard counted the parity error", keyboard.parityErrCount, 1);
        check("keyboard got 55", keyboard.rxBytes[6], 8'h55);
        busIdle("after bad parity");

        // timing the keyboard measured
        check("clock inhibit >= 100 us", keyboard.minInhibitNs >= 100000.0, 1);

        repeat (2000) @(posedge clk);
        check("no stray words", wordHead, wordTail);
        check("no stray frames", respCount, rp);
        check("keyboard received 7 bytes", keyboard.rxCount, 7);
        check("no clock glitch: one inhibit per byte sent", keyboard.inhibitCount, 7);   // none while loading
        check("uart errors", uartErrCount, 0);

        if (errors == 0) $display("PASS: PioPs2 testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #2000000000; $display("TIMEOUT"); $finish; end
endmodule
