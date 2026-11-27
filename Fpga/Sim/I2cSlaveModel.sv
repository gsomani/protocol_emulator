// Behavioural I2C slave for simulation: a 256-byte register file behind a 7-bit
// address, on an open-drain bus (sda and scl are wire-AND; the testbench supplies
// the pull-ups).
//   write: the first byte after the address sets the register pointer, the
//          following bytes are stored there and the pointer advances
//   read:  bytes come from the pointer, which advances; the master's NAK ends it
// STRETCH_NS > 0 holds SCL low that long after the ACK of every byte (clock stretching).
// Counters tell the testbench what happened on the bus, and two timing minima:
// minStartHold (SDA fall to the next SCL fall) and minStopSetup (SCL rise to SDA rise at a stop).
`timescale 1ns/1ps
`default_nettype none

module I2cSlaveModel #(
    parameter logic [6:0] ADDR       = 7'h50,
    parameter integer     STRETCH_NS = 0
) (
    inout wire sda,
    inout wire scl
);
    logic [7:0] mem [0:255];
    logic       sdaLow = 1'b0, sclLow = 1'b0;
    assign sda = sdaLow ? 1'b0 : 1'bz;
    assign scl = sclLow ? 1'b0 : 1'bz;

    initial begin : init
        integer i;
        for (i = 0; i < 256; i = i + 1) mem[i] = 8'(i * 7 + 3);
    end

    real        minStartHold = 1.0e9, minStopSetup = 1.0e9;      // ns
    real        tStart = 0.0, tSclRise = 0.0;
    logic       startPending = 1'b0;
    integer     startCount = 0, repStartCount = 0, stopCount = 0, nakCount = 0, byteCount = 0;
    logic       active = 1'b0;      // addressed and taking part in the transaction
    logic       inFrame = 1'b0;     // between a start and a stop
    logic       readPhase = 1'b0;   // slave is sending
    logic       gotPointer = 1'b0;
    logic       masterNak = 1'b0;
    logic [3:0] bitCnt = 4'd0;      // rising SCL edges seen in this byte (9 = the ACK clock)
    logic [7:0] shift = 8'd0;
    logic [7:0] pointer = 8'd0;
    logic       firstByte = 1'b1;

    // start / repeated start: SDA falls while SCL is high
    always @(negedge sda) if (scl === 1'b1) begin
        if (inFrame) repStartCount = repStartCount + 1; else startCount = startCount + 1;
        inFrame = 1'b1;  active = 1'b0;  firstByte = 1'b1;  readPhase = 1'b0;
        tStart = $realtime;  startPending = 1'b1;
        gotPointer = 1'b0;  bitCnt = 4'd0;  sdaLow = 1'b0;  masterNak = 1'b0;
    end

    // stop: SDA rises while SCL is high
    always @(posedge sda) if (scl === 1'b1) begin
        if (inFrame) begin
            stopCount = stopCount + 1;
            if ($realtime - tSclRise < minStopSetup) minStopSetup = $realtime - tSclRise;
        end
        inFrame = 1'b0;  active = 1'b0;  sdaLow = 1'b0;
    end

    always @(posedge scl) tSclRise = $realtime;

    always @(negedge scl) if (startPending) begin
        if ($realtime - tStart < minStartHold) minStartHold = $realtime - tStart;
        startPending = 1'b0;
    end

    always @(posedge scl) if (inFrame && (firstByte || active)) begin
        if (bitCnt < 4'd8) begin
            if (!readPhase) shift = {shift[6:0], sda};
            bitCnt = bitCnt + 4'd1;
        end else begin                           // the ACK clock
            if (readPhase) begin
                masterNak = sda;
                if (sda) nakCount = nakCount + 1;
            end
            bitCnt = 4'd9;
        end
    end

    always @(negedge scl) if (inFrame && (firstByte || active)) begin
        if (bitCnt == 4'd8 && !readPhase) begin  // a byte from the master is complete
            byteCount = byteCount + 1;
            if (firstByte) begin
                firstByte = 1'b0;
                if (shift[7:1] == ADDR) begin
                    active = 1'b1;  readPhase = shift[0];  sdaLow = 1'b1;       // ACK
                end else begin
                    active = 1'b0;                                              // not for us: stay silent
                end
            end else if (!gotPointer) begin
                gotPointer = 1'b1;  pointer = shift;  sdaLow = 1'b1;
            end else begin
                mem[pointer] = shift;  pointer = pointer + 8'd1;  sdaLow = 1'b1;
            end
            if (active && STRETCH_NS > 0) begin
                sclLow = 1'b1;  #(STRETCH_NS);  sclLow = 1'b0;
            end
        end else if (bitCnt == 4'd8 && readPhase) begin  // last data bit sent: release SDA for the master's ACK
            sdaLow = 1'b0;
        end else if (bitCnt == 4'd9) begin               // ACK clock finished
            sdaLow = 1'b0;  bitCnt = 4'd0;
            if (readPhase) begin
                if (masterNak) active = 1'b0;
                else begin shift = mem[pointer];  pointer = pointer + 8'd1;  sdaLow = !shift[7]; end
            end
        end else if (readPhase && bitCnt != 4'd0) begin  // next data bit
            sdaLow = !shift[7 - bitCnt];
        end
    end
endmodule
