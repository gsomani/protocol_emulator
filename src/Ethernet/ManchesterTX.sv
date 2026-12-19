// The 10BASE-T transmitter's bit timing: nibbles from the MAC in, Manchester line levels out (the numbers below are for 12 clocks a bit, 120 MHz, the default; the chip uses 6 at 60 MHz).
//
// The MAC side is the transmit half of MII: clockTX (TX_CLK) runs at 2.5 MHz, one nibble period = 4 bits = 48 clocks,
// high for the first 24. The MAC (a PIO engine: 30 MHz on the chip, 27 MHz on the earlier FPGA top) sets dataTX (TXD) and enableTX (TX_EN) after it sees
// clockTX rise. Both come from another clock domain, so they go through two flops here, and they are taken at the end
// of the period (clock 47), about 390 ns after the rise: the MAC has that long to change them. The nibble taken at
// the end of one period goes on the line during the next.
//
// Line: bit 0 of the nibble first. A bit is 12 clocks (100 ns), each half 6 (50 ns). The first half is the
// complement of the bit and the second half the bit (IEEE 802.3 clause 7.3.1.1): a 1 goes low -> high in the middle
// of the bit, a 0 high -> low.
//
// After the last nibble (enableTX low at the end of a period) comes the start of idle, TP_IDL (clause 14.3.1.2.1):
// one last high of START_OF_IDLE_CLOCKS (36, 300 ns; 250-350 ns allowed), counted from the edge that starts it, then
// the line is released (0 V). After a 1, whose second half is already high, the high goes on for 30 more clocks;
// after a 0 (second half low) the line goes high at the end of the bit for 36. Both fit in the next nibble period
// (48 clocks), so a frame that starts one period later finds the line free.
`default_nettype none

module ManchesterTX #(
    parameter int CLOCKS_PER_HALF_BIT  = 6,       // 120 MHz / 20 MHz
    parameter int START_OF_IDLE_CLOCKS = 36       // 300 ns of high after the last mid-bit transition (250-350 ns)
) (
    input  logic       clk,                       // 120 MHz
    input  logic       rstN,
    input  logic       enableTX,                  // TX_EN, asynchronous (the MAC's domain)
    input  logic [3:0] dataTX,                    // TXD, asynchronous; bit 0 goes first
    output logic       clockTX,                   // TX_CLK, 2.5 MHz
    output logic       driveLine,                 // 1: the line is driven to levelLine; 0: released (idle, 0 V)
    output logic       levelLine,                 // 1 = positive (TD+ above TD-), 0 = negative
    output logic       busy                       // a frame or its TP_IDL is on the line
);
    localparam int HALF_BITS = $clog2(CLOCKS_PER_HALF_BIT);
    localparam int IDLE_BITS = $clog2(START_OF_IDLE_CLOCKS + 1);

    // where we are in the nibble period, free running like TX_CLK: the clock in the half-bit, the half, the bit.
    // Three counters rather than one divided by 12 (the bit and half from a division made the longest path at 120 MHz).
    logic [HALF_BITS-1:0] halfClock;
    logic                 secondHalf;
    logic [1:0]           bitIndex;
    logic                 endOfHalf, lastPhase;
    assign endOfHalf = halfClock == HALF_BITS'(CLOCKS_PER_HALF_BIT - 1);
    assign lastPhase = endOfHalf && secondHalf && bitIndex == 2'd3;
    always_ff @(posedge clk) begin
        if (!rstN) begin
            halfClock  <= '0;
            secondHalf <= 1'b0;
            bitIndex   <= '0;
        end else if (endOfHalf) begin
            halfClock  <= '0;
            secondHalf <= !secondHalf;
            if (secondHalf) bitIndex <= bitIndex + 1'b1;
        end else begin
            halfClock  <= halfClock + 1'b1;
        end
    end
    // TX_CLK goes to another clock domain (the MAC's synchroniser), so it comes straight from a flop: a compare of
    // the counters could glitch while they change. High for bits 0 and 1 of the period (24 clocks), low for 2 and 3.
    // At the end of bit 3 or 0 the next bit is 0 or 1 (high); at the end of bit 1 or 2 it is 2 or 3 (low).
    always_ff @(posedge clk) begin
        if (!rstN)                        clockTX <= 1'b1;
        else if (endOfHalf && secondHalf) clockTX <= bitIndex[1] == bitIndex[0];
    end

    // the MAC's signals, into this domain (settled long before they are taken at lastPhase)
    logic [4:0] syncA, syncB;
    always_ff @(posedge clk) begin
        syncA <= {enableTX, dataTX};
        syncB <= syncA;
    end

    // the nibble on the line in this period, and the start of idle after the last one
    logic [3:0]           nibble;
    logic                 sending;
    logic [IDLE_BITS-1:0] idleCount;              // clocks of TP_IDL high left
    always_ff @(posedge clk) begin
        if (!rstN) begin
            nibble    <= '0;
            sending   <= 1'b0;
            idleCount <= '0;
        end else if (lastPhase) begin
            nibble  <= syncB[3:0];
            sending <= syncB[4];
            // the frame ends here: the line was high for the last half-bit if the last bit was a 1
            if (sending && !syncB[4])
                idleCount <= IDLE_BITS'(START_OF_IDLE_CLOCKS - (nibble[3] ? CLOCKS_PER_HALF_BIT : 0));
            else
                idleCount <= '0;
        end else if (idleCount != '0) begin
            idleCount <= idleCount - 1'b1;
        end
    end

    always_comb begin
        if (sending) begin
            driveLine = 1'b1;
            levelLine = secondHalf ? nibble[bitIndex] : !nibble[bitIndex];
        end else begin
            driveLine = idleCount != '0;
            levelLine = 1'b1;
        end
    end
    assign busy = sending || idleCount != '0;
endmodule
