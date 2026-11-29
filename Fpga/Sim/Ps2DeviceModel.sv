// A PS/2 keyboard for the testbench (the Pico's Ps2Device firmware does the same):
// open-drain CLK and DATA, clock 12.5 kHz. It answers host commands the way a
// keyboard does, after a pause:
//   FF reset            -> FA AA
//   ED set LEDs         -> FA, then the next byte (the LED mask) -> FA
//   EE echo             -> EE
//   F2 identify         -> FA AB 83
//   F4 enable reporting -> FA, then the scan codes 1C F0 1C E0 75 E0 F0 75
//   a byte with bad parity -> FE (resend)
//   anything else       -> FA
// The host starts a send by holding CLK low for at least 100 us and then pulling
// DATA low and releasing CLK; the model clocks in 8 data bits, the parity bit and the
// stop bit, and acknowledges with DATA low and one more clock pulse.
`timescale 1ns/1ps
`default_nettype none

module Ps2DeviceModel #(
    parameter real HALF_NS  = 40000.0,       // clock low time and high time
    parameter real REPLY_NS = 1000000.0,     // pause before the first reply byte
    parameter real GAP_NS   = 300000.0       // pause between reply bytes
) (
    inout wire clk,
    inout wire data
);
    reg clkLow = 0, dataLow = 0;
    assign clk  = clkLow  ? 1'b0 : 1'bz;
    assign data = dataLow ? 1'b0 : 1'bz;

    // what the testbench checks
    integer rxCount = 0, parityErrCount = 0, sentCount = 0, inhibitCount = 0;
    reg [7:0] rxBytes [0:31];
    real minInhibitNs = 1.0e9;

    reg [7:0] queue [0:31];
    integer qHead = 0, qTail = 0;
    reg ledNext = 0;
    reg firstOfReply = 0;                       // the next byte starts a reply (longer pause)

    task push(input [7:0] b);
        begin queue[qTail % 32] = b; qTail = qTail + 1; end
    endtask

    // one frame from the device: start, 8 data bits LSB first, odd parity, stop
    task sendFrame(input [7:0] b);
        reg [10:0] bits;
        integer i;
        begin
            bits = {1'b1, ~(^b), b, 1'b0};
            for (i = 0; i < 11; i = i + 1) begin
                dataLow = !bits[i];
                #(HALF_NS / 2.0);
                clkLow = 1;
                #(HALF_NS);
                clkLow = 0;
                #(HALF_NS / 2.0);
            end
            dataLow = 0;
            sentCount = sentCount + 1;
        end
    endtask

    // a byte from the host: the host has released CLK with DATA low
    reg [7:0] hostByte;
    reg hostParity, hostStop;
    task receiveFromHost;
        integer i;
        reg bitVal;
        begin
            for (i = 0; i < 10; i = i + 1) begin
                clkLow = 1;
                #(HALF_NS);
                bitVal = (data !== 1'b0);                 // sampled at the rising edge
                if (i < 8) hostByte[i] = bitVal;
                else if (i == 8) hostParity = bitVal;
                else hostStop = bitVal;
                clkLow = 0;
                #(HALF_NS);
            end
            dataLow = 1;                                  // acknowledge
            #5000;
            clkLow = 1;
            #(HALF_NS);
            clkLow = 0;
            dataLow = 0;
            rxBytes[rxCount % 32] = hostByte;
            rxCount = rxCount + 1;
            reply;
        end
    endtask

    task reply;
        begin
            firstOfReply = 1;
            if ((^hostByte) == hostParity || !hostStop) begin       // odd parity: ones in data + parity must be odd
                parityErrCount = parityErrCount + 1;
                push(8'hFE);
            end else if (ledNext) begin
                ledNext = 0;
                push(8'hFA);
            end else begin
                case (hostByte)
                    8'hFF: begin push(8'hFA); push(8'hAA); end
                    8'hED: begin push(8'hFA); ledNext = 1; end
                    8'hEE: push(8'hEE);
                    8'hF2: begin push(8'hFA); push(8'hAB); push(8'h83); end
                    8'hF4: begin
                        push(8'hFA);
                        push(8'h1C); push(8'hF0); push(8'h1C);
                        push(8'hE0); push(8'h75); push(8'hE0); push(8'hF0); push(8'h75);
                    end
                    default: push(8'hFA);
                endcase
            end
        end
    endtask

    real t0;
    initial begin
        forever begin
            if (clk === 1'b0 && !clkLow) begin
                // the host holds the clock low: a send request if DATA is then pulled low
                // (checked again after a moment: the net lags a release of the model's own drive)
                #100;
                if (clk === 1'b0 && !clkLow) begin
                    inhibitCount = inhibitCount + 1;
                    t0 = $realtime - 100;
                    while (clk === 1'b0) #1000;
                    if ($realtime - t0 < minInhibitNs) minInhibitNs = $realtime - t0;
                    if (data === 1'b0) receiveFromHost;
                end
            end else if (qHead != qTail) begin
                #(firstOfReply ? REPLY_NS : GAP_NS);
                if (clk !== 1'b0 && data !== 1'b0) begin
                    firstOfReply = 0;
                    sendFrame(queue[qHead % 32]);
                    qHead = qHead + 1;
                end
            end else begin
                #1000;
            end
        end
    end
endmodule
