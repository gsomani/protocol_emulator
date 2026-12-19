// The receive side of the PHY's MII: the bits of ManchesterRX into nibbles for the MAC (a PIO engine: 30 MHz on the chip, 27 MHz on the earlier FPGA top).
//
// While the carrier is on, the bits go through an 8-bit window until it holds the start frame delimiter D5 (the
// preamble's 10101010 then 10101011, bit 0 of a byte first). The nibbles after it are the frame: bit 0 of a nibble
// is the first one received, and the low nibble of a byte comes first. Bits left over at the end that do not make a
// nibble (dribble bits) are dropped.
//
// Unlike MII, RX_CLK only runs while there is something to say, which suits a PIO program waiting with `wait 1 pin`:
//   * every nibble: RXD = the nibble and RX_DV = 1, then RX_CLK rises
//   * after the last one (the carrier went off): RX_DV = 0, then RX_CLK rises once more
// So at every rise of RX_CLK the MAC reads RXD and RX_DV, and RX_DV = 0 ends the frame. The preamble and the
// delimiter are not passed on. RX_CLK is high for HIGH_CLOCKS and two rises are at least MIN_PERIOD clocks apart
// (a nibble takes 48), so a slow synchroniser on the MAC's side sees every one; RXD and RX_DV change only at a rise.
`default_nettype none

module MIIRXAlign #(
    parameter int HIGH_CLOCKS = 20,               // RX_CLK high time (167 ns)
    parameter int MIN_PERIOD  = 40                // clocks between two rises (333 ns)
) (
    input  logic       clk,                       // 120 MHz
    input  logic       rstN,
    input  logic       bitValid,                  // from ManchesterRX
    input  logic       bitValue,
    input  logic       carrier,
    output logic [3:0] dataRX,                    // RXD
    output logic       validRX,                   // RX_DV
    output logic       clockRX                    // RX_CLK
);
    localparam int COUNT_BITS = $clog2(MIN_PERIOD + 1);

    // finding the delimiter, then collecting nibbles
    logic [6:0] window;                           // the last 7 bits, the newest in bit 6
    logic       inFrame;
    logic [3:0] nibble;
    logic [1:0] nibbleBits;
    logic       nibbleDone, frameDone;            // pulses: a nibble to pass on, the frame ended
    logic [7:0] nextWindow;
    assign nextWindow = {bitValue, window};        // with this bit: the last 8
    always_ff @(posedge clk) begin
        nibbleDone <= 1'b0;
        frameDone  <= 1'b0;
        if (!rstN || !carrier) begin
            window     <= '0;
            nibbleBits <= '0;
            inFrame    <= 1'b0;
            if (rstN && inFrame) frameDone <= 1'b1;
        end else if (bitValid) begin
            if (!inFrame) begin
                window <= nextWindow[7:1];
                if (nextWindow == 8'hD5) begin
                    inFrame    <= 1'b1;
                    nibbleBits <= '0;
                end
            end else begin
                nibble     <= {bitValue, nibble[3:1]};
                nibbleBits <= nibbleBits + 1'b1;
                if (nibbleBits == 2'd3) nibbleDone <= 1'b1;
            end
        end
    end

    // RX_CLK: a rise for every nibble and one for the end, spaced by MIN_PERIOD. A nibble or the end can wait while
    // the clock is too recent (the end follows the last nibble by about 16 clocks).
    logic [3:0]            pendingNibble;
    logic                  nibblePending, endPending;
    logic [COUNT_BITS-1:0] sinceRise;              // clocks since the last rise, saturating at MIN_PERIOD
    logic                  canRise;
    assign canRise = sinceRise == COUNT_BITS'(MIN_PERIOD);
    always_ff @(posedge clk) begin
        if (!rstN) begin
            nibblePending <= 1'b0;
            endPending    <= 1'b0;
            sinceRise     <= COUNT_BITS'(MIN_PERIOD);
            dataRX        <= '0;
            validRX       <= 1'b0;
            clockRX       <= 1'b0;
        end else begin
            if (nibbleDone) begin
                pendingNibble <= nibble;
                nibblePending <= 1'b1;
            end
            if (frameDone) endPending <= 1'b1;

            if (canRise && nibblePending) begin
                dataRX        <= pendingNibble;
                validRX       <= 1'b1;
                clockRX       <= 1'b1;
                sinceRise     <= '0;
                nibblePending <= nibbleDone;                       // a new nibble in the same clock stays
            end else if (canRise && endPending && !nibbleDone) begin
                validRX    <= 1'b0;
                clockRX    <= 1'b1;
                sinceRise  <= '0;
                endPending <= frameDone;
            end else begin
                if (!canRise) sinceRise <= sinceRise + 1'b1;
                if (sinceRise == COUNT_BITS'(HIGH_CLOCKS - 1)) clockRX <= 1'b0;     // low after HIGH_CLOCKS
            end
        end
    end
endmodule
