// Formal check of HostUartTx: the line it drives against an 8N1 waveform reference, for any byte stream.
//
// Reference: a byte taken on the clock where valid and ready are both high goes out from the next clock as ten bit times of CLKS_PER_BIT
// clocks each: a start bit (0), the eight data bits LSB first, a stop bit (1). Checked on every clock: the line is the reference's bit,
// the line is high (idle or stop) whenever no byte is in flight, and ready is high exactly when no byte is in flight (the next byte starts
// right after the stop bit: a stop bit lasts CLKS_PER_BIT + 1 clocks between back-to-back bytes, the ready clock).
//
// Proved without a bound (k-induction), at the chip's bit time (30 MHz / 3 Mbaud: 10 clocks), at 43 clocks (5 MHz / 115200, the first
// ASIC's) and at 2 and 3 clocks per bit; the
// invariants relating the reference's bit clock to the transmitter's counters are below. HostUartTx needs at least 2 clocks per bit
// (its counter would have no bits at 1).
`default_nettype none

module HostUartTxFormal #(
    parameter int CLK_HZ = 5_000_000,
    parameter int BAUD   = 115_200
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       valid,
    input  logic [7:0] data
);
    localparam int CPB    = (CLK_HZ + BAUD / 2) / BAUD;   // clocks per bit, as HostUartTx
    localparam int FRAME  = 10 * CPB;                     // clocks a byte takes, start bit to stop bit
    localparam int T_W    = $clog2(FRAME + 1);

    ByteStreamIf bytes ();
    assign bytes.valid = valid;
    assign bytes.data  = data;
    logic tx;
    HostUartTx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) dut (.clk, .rstN, .bytes(bytes), .tx);

    // ---------------------------------------------------------------- the reference
    logic           pastValid = 1'b0;
    logic           busy;                   // a byte is in flight
    logic [T_W-1:0] t;                      // its clock, 1 .. FRAME
    logic [7:0]     d;
    always_ff @(posedge clk) begin
        pastValid <= 1'b1;
        if (!rstN) busy <= 1'b0;
        else if (!busy) begin
            if (valid) begin busy <= 1'b1; t <= T_W'(1); d <= data; end        // taken (ready is !busy, checked below)
        end else if (32'(t) == FRAME) busy <= 1'b0;
        else t <= t + 1'b1;
    end

    logic [3:0] bitNo;                      // 0 start, 1..8 data, 9 stop
    logic       refBit;
    assign bitNo  = 4'((32'(t) - 1) / CPB);
    assign refBit = (bitNo == 4'd0) ? 1'b0 : (bitNo == 4'd9) ? 1'b1 : d[bitNo - 4'd1];

    always_comb begin
        if (!pastValid) assume (!rstN);
        if (pastValid && rstN) begin
            assert (bytes.ready == !busy);
            assert (tx == (busy ? refBit : 1'b1));
        end
    end

    // ---------------------------------------------------------------- induction invariants
    logic [17:0] shiftRef;
    assign shiftRef = {9'h1FF, 1'b1, d} >> bitNo;                // shifted once per bit time, ones in from the top
    always_comb begin
        if (pastValid && rstN) begin
            if (busy) begin
                assert (32'(t) >= 1 && 32'(t) <= FRAME);
                assert (32'(dut.periodsLeft) == 10 - 32'(bitNo));
                assert (32'(dut.cnt) == CPB - 1 - (32'(t) - 1) % CPB);
                assert (dut.shift == shiftRef[8:0]);
            end else begin
                assert (dut.periodsLeft == 4'd0);
            end
        end
    end

    // ---------------------------------------------------------------- reachability
    logic [1:0] bytesDone;
    always_ff @(posedge clk)
        if (!rstN) bytesDone <= '0;
        else if (busy && 32'(t) == FRAME && bytesDone != 2'd3) bytesDone <= bytesDone + 2'd1;
    always_comb cover (pastValid && rstN && bytesDone == 2'd1 && busy && t == T_W'(1));    // a second byte right after the first
endmodule
