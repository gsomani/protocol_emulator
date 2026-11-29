// The host side of the UART link, shared by the PioI2cTb, PioPs2Tb and PioSwdTb testbenches.
// Include it inside a module that already has:
//   clk, rstN, uartTx (from the FPGA), uartRx (to the FPGA), uartFrameError, `errors` and TbCheck.svh,
//   localparam real    BIT_NS      the UART bit time
//   localparam integer RESP_BYTES  room for the bytes the FPGA sends back
//   localparam integer WAIT_CLOCKS how long to wait for one frame before giving up
//   localparam integer SLOTS       how many frame files the testbench reads
// What it gives the testbench:
//   sendSlot(slot, name)   send frames[slot] and check the FPGA acknowledges it with status 0
//   expectAck(status, name) check the next acknowledgement
//   nextWord               take the next RX word into gotWord
//   readSlot is left to the testbench: it fills frames[] and frameBytes[] from its own files.

// ------------------------------------------------------------ what the FPGA sends back
ByteStreamIf respBytes ();
logic        respErr;
logic [7:0]  resp [0:RESP_BYTES - 1];
integer      respCount = 0, rp = 0, uartErrCount = 0;
HostUartRx monitor (.clk(clk), .rstN(rstN), .rx(uartTx), .bytes(respBytes), .frameError(respErr));
always @(posedge clk) begin
    if (respBytes.valid) begin resp[respCount] <= respBytes.data; respCount <= respCount + 1; end
    if (respErr || uartFrameError) uartErrCount <= uartErrCount + 1;
end

// frames are taken apart in arrival order: acknowledgements and RX words are queued
logic [2:0]  ackQ [0:63];
logic [31:0] wordQ [0:63];
integer ackHead = 0, ackTail = 0, wordHead = 0, wordTail = 0;
logic   gaveUp = 1'b0;                 // a frame never arrived: stop waiting for the rest

task waitBytes(input integer n);
    integer t;
    begin
        t = 0;
        while (respCount < rp + n && t < WAIT_CLOCKS) begin @(posedge clk); t = t + 1; end
    end
endtask

// take the next complete frame from the FPGA (blocks, with a timeout)
task getFrame;
    integer k, n;
    begin
        waitBytes(4);
        if (respCount < rp + 4) begin
            errors = errors + 1;  $display("FAIL: no frame from the FPGA");  gaveUp = 1'b1;
        end else if (resp[rp + 2] == 8'h81) begin               // acknowledgement: status in the first payload byte
            waitBytes(6);
            ackQ[ackTail % 64] = resp[rp + 4][2:0];  ackTail = ackTail + 1;
            rp = rp + 6;
        end else begin                                          // RX data: n little-endian words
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

// ------------------------------------------------------------ frames to the FPGA
logic [7:0] frames [0:SLOTS * 128 - 1];
integer frameBytes [0:SLOTS - 1];
integer fd, nextFileByte, slotIdx;

task sendUartByte(input logic [7:0] b);          // 8N1, least significant bit first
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
