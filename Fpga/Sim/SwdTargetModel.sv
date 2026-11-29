// A multidrop SWD debug port for the testbench (SW-DP v2 behaviour, like the RP2040 and RP2350):
//  * it listens after a line reset (at least 50 clocks of SWDIO high, then a low idle clock) and
//    ignores everything, without driving SWDIO, until a TARGETSEL write names it (TARGET_ID);
//  * a request is 8 bits (start, APnDP, RnW, A2, A3, parity, stop, park); a bad one makes it
//    deaf until the next line reset (the 16-bit JTAG-to-SWD select sequence looks like one,
//    so badRequestCount is 1 after a normal connect);
//  * a selected DP acknowledges OK (or WAIT for the first WAIT_FIRST requests), then reads
//    return 32 data bits and a parity bit, writes take 32 data bits and a parity bit;
//  * registers: DP 0 DPIDR (read) / ABORT (write), 4 CTRL/STAT (the power-up request bits
//    are echoed as acknowledge bits), 8 SELECT, C RDBUFF (read; a write there is TARGETSEL).
// Timing follows the protocol: the target samples SWDIO on rising SWCLK edges and drives its
// acknowledge and data just after a rising edge, so the host sees each bit before the next one.
// Edge numbers count rising edges from the request's start bit: 1-8 request, 9 turnaround,
// 10-12 acknowledge, then data (read: 12 to 44, parity after 44; write: 14 to 45, parity at 46).
`timescale 1ns/1ps
`default_nettype none

module SwdTargetModel #(
    parameter [31:0] TARGET_ID  = 32'h01002927,
    parameter [31:0] DPIDR      = 32'h0BC12477,
    parameter integer WAIT_FIRST = 0
) (
    input wire swclk,
    inout wire swdio
);
    reg driveEn = 0, driveVal = 1;
    assign swdio = driveEn ? driveVal : 1'bz;

    // what the testbench checks
    integer requestCount = 0, okCount = 0, waitCount = 0, badRequestCount = 0, tselCount = 0;
    integer resetCount = 0, dataParityErrors = 0;
    reg selected = 0;
    reg [31:0] select = 0, ctrlStat = 0, rdBuff = 0, lastWriteData = 0;
    reg [3:0]  lastWriteAddr = 0;
    reg        lastWriteAp = 0;

    localparam S_IDLE = 0, S_REQ = 1, S_XFER = 2, S_ERR = 3;
    integer state = S_ERR, n = 0, ones = 0, waitsLeft = WAIT_FIRST;
    reg ready = 0, prevBit = 0;
    reg [7:0] req = 0;
    reg ap, rnw, isTsel;
    reg [1:0] addr;
    reg [2:0] ack;
    reg [31:0] wdata, rdata;
    reg wparity;

    function [31:0] readValue(input apSel, input [1:0] a);
        begin
            if (apSel) readValue = 32'h0;
            else case (a)
                2'd0: readValue = DPIDR;
                2'd1: readValue = ctrlStat | (ctrlStat[28] ? 32'h2000_0000 : 32'h0)       // CDBGPWRUPREQ -> ACK
                                          | (ctrlStat[30] ? 32'h8000_0000 : 32'h0);      // CSYSPWRUPREQ -> ACK
                2'd2: readValue = select;
                default: readValue = rdBuff;
            endcase
        end
    endfunction

    always @(posedge swclk) begin
        reg s;
        s = swdio;
        case (state)
            // waiting for a request: ones are counted for the line reset, a 1 after a 0 starts a request
            S_IDLE, S_ERR: begin
                if (s) begin
                    if (state == S_IDLE && ready && !prevBit) begin
                        state = S_REQ;  n = 1;  req = {s, 7'b0};
                    end else ones = ones + 1;
                end else begin
                    if (ones >= 50) begin
                        ready = 1;  selected = 0;  state = S_IDLE;  resetCount = resetCount + 1;
                    end
                    ones = 0;
                end
                prevBit = s;
            end
            S_REQ: begin
                n = n + 1;
                req = {s, req[7:1]};                                   // bits arrive LSB first
                if (n == 8) begin
                    ap = req[1];  rnw = req[2];  addr = req[4:3];
                    if (!req[0] || req[6] || !req[7] || (req[5] != (ap ^ rnw ^ req[3] ^ req[4]))) begin
                        badRequestCount = badRequestCount + 1;  state = S_ERR;  ones = 0;
                    end else begin
                        isTsel = !ap && !rnw && addr == 2'b11;
                        if (!isTsel && !selected) begin state = S_ERR;  ones = 0; end   // not addressed: stay silent
                        else begin
                            requestCount = requestCount + 1;
                            if (!isTsel) begin
                                if (waitsLeft > 0) begin waitsLeft = waitsLeft - 1;  ack = 3'b010;  waitCount = waitCount + 1; end
                                else begin ack = 3'b001;  okCount = okCount + 1; end
                            end
                            state = S_XFER;
                        end
                    end
                end
            end
            S_XFER: begin
                n = n + 1;
                if (!isTsel && n >= 9 && n <= 11) begin               // acknowledge, LSB first
                    #1 driveEn = 1;  driveVal = ack[n - 9];
                end
                if (n == 12) begin
                    if (!isTsel && ack == 3'b001 && rnw) begin        // read: data bit 0 follows the acknowledge
                        rdata = readValue(ap, addr);  rdBuff = rdata;
                        #1 driveEn = 1;  driveVal = rdata[0];
                    end else begin
                        #1 driveEn = 0;                               // write or WAIT: the line is released for the turnaround
                    end
                end
                if (!isTsel && ack == 3'b001 && rnw) begin
                    if (n >= 13 && n <= 43) begin #1 driveVal = rdata[n - 12]; end
                    else if (n == 44) begin #1 driveVal = ^rdata; end   // even parity
                    else if (n == 45) begin #1 driveEn = 0; end
                    if (n == 46) begin state = S_IDLE;  prevBit = 0; end
                end else if (n >= 14 && n <= 45 && (isTsel || ack == 3'b001)) begin
                    wdata[n - 14] = s;                                // write data, LSB first
                end else if (n == 46 && (isTsel || ack == 3'b001)) begin
                    wparity = s;
                    if (wparity != ^wdata) dataParityErrors = dataParityErrors + 1;
                    if (isTsel) begin
                        tselCount = tselCount + 1;
                        selected = (wdata == TARGET_ID);
                    end else begin
                        lastWriteAp = ap;  lastWriteAddr = {addr, 2'b00};  lastWriteData = wdata;
                        if (!ap) case (addr)
                            2'd1: ctrlStat = wdata;
                            2'd2: select = wdata;
                            default: ;
                        endcase
                    end
                    state = S_IDLE;  prevBit = 0;
                end
                if (n == 13 && !isTsel && ack != 3'b001) begin state = S_IDLE;  prevBit = 0; end
            end
        endcase
    end
endmodule
