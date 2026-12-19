// Formal round trip of the 10BASE-T PHY: EthernetTX's pads wired straight into EthernetRX's inputs, at 120 MHz (PHY_60 = 1: at the
// chip's 60 MHz, 6 clocks a bit, with the settings of src/PioAsicEthernet.sv), ideal
// timing (no jitter, no skew between the wires, no delay on the line).
//
// A MAC model drives TXD / TX_EN as the PIO engine would, changing them one clock after each rise of TX_CLK: an idle
// time of any length, then a preamble of 0x5 nibbles (any number from MIN_PREAMBLE to 15), the delimiter's high
// nibble D, then up to MAX_DATA free data nibbles, then TX_EN low for good. Every choice (when to start, how long the
// preamble, each nibble, when to stop) is a free input. Link pulses come every NLP_PERIOD_CLOCKS while the line is
// idle, so a frame can start at any point relative to one, and pulses follow the frame.
//
// A scoreboard keeps the data nibbles sent, and checks at every rise of RX_CLK:
//   * RX_DV = 1: the frame's data has started, a nibble was sent that has not come out yet, and RXD is the next one
//     in order (the preamble and the delimiter are not passed on);
//   * RX_DV = 0: the frame has ended at the MAC (TX_EN low), every nibble sent has come out, and it is the first such
//     rise; after it there are no more rises (the start of idle and the link pulses give none).
// and, so that "comes out" is shown and not just "nothing wrong comes out": nibble k (from 0) comes out at most
// DATA_LATENCY + 48 k clocks after the MAC put the first data nibble on TXD, and the end rise at most END_LATENCY
// clocks after the MAC dropped TX_EN.
//
// Bounded (bmc, 700 clocks): every frame that ends within the bound is checked whole, with a link pulse after it if
// one fits, and every longer one up to the bound; see EthernetLoop.sby.
//
// The preamble the receiver needs. ManchesterRX turns the carrier on after 16 preamble bits and MIIRXAlign then needs
// the 8 bits of 10101011, so 24 bits (5 nibbles of 0x5 and the D) are enough after reset or a long idle, when the
// line reads low and the first edge is a mid-bit edge. After a link pulse or a frame's start of idle the line reads
// high (PairInput holds it), so the first edge is a bit boundary: one bit is lost, and with 5 nibbles the delimiter
// is missed (the bmc with MIN_PREAMBLE = 5 fails, a frame that starts right after a link pulse). With 6 nibbles every
// frame comes through; a real frame has 15.
`default_nettype none

module EthernetLoopFormal #(
    parameter int MIN_PREAMBLE      = 6,          // 0x5 nibbles before the D: the receiver needs this many (15 in a real frame)
    parameter int MAX_DATA          = 4,          // data nibbles in the frame, at most
    parameter int NLP_PERIOD_CLOCKS = 100,        // link pulses: scaled down from 16 ms so that they come into the bound
    parameter int DATA_LATENCY      = 100,        // clocks from the first data nibble on TXD to its rise of RX_CLK, at most (99)
    parameter int END_LATENCY       = 100,        // clocks from TX_EN low at the MAC to the end rise of RX_CLK, at most (66-92)
    parameter bit PHY_60            = 1'b0        // 1: the chip's PHY (src/PioAsicEthernet.sv): 60 MHz, 6 clocks a bit, the receiver on both edges
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       startIn,                   // free: start the frame at this TX_CLK rise (while idle)
    input  logic       delimiterIn,               // free: end the preamble here (once MIN_PREAMBLE nibbles are out)
    input  logic       stopIn,                    // free: end the frame here (instead of another data nibble)
    input  logic [3:0] nibbleIn                   // free: the data nibble to send
);
    localparam int CLOCKS_PER_NIBBLE = PHY_60 ? 24 : 48;       // four bits of 12 or 6 clocks
    localparam int COUNT_BITS        = $clog2(MAX_DATA + 1);

    logic pastValid = 1'b0;
    always_ff @(posedge clk) pastValid <= 1'b1;
    always_comb begin
        if (!pastValid) assume (!rstN);
        else            assume (rstN);
    end

    // ---------------------------------------------------------------- the PHY, transmitter into receiver
    logic       enableTX, clockTX, busyTX, plusTD, minusTD;
    logic [3:0] dataTX;
    EthernetTX #(.NLP_PERIOD_CLOCKS(NLP_PERIOD_CLOCKS), .NLP_PULSE_CLOCKS(PHY_60 ? 6 : 12), .CLOCKS_PER_HALF_BIT(PHY_60 ? 3 : 6),
                 .START_OF_IDLE_CLOCKS(PHY_60 ? 18 : 36)) transmitter (
        .clk(clk), .rstN(rstN), .enableTX(enableTX), .dataTX(dataTX), .clockTX(clockTX), .busy(busyTX),
        .plusTD(plusTD), .minusTD(minusTD));

    logic       lineRX, validRX, clockRX, carrier;
    logic [3:0] dataRX;
    EthernetRX #(.HALF_SAMPLES(PHY_60), .CLOCKS_PER_BIT(PHY_60 ? 6 : 12), .FRACTION(PHY_60 ? 64 : 32), .HIGH_CLOCKS(PHY_60 ? 10 : 20),
                 .MIN_PERIOD(PHY_60 ? 20 : 40)) receiver (
        .clk(clk), .rstN(rstN), .plusRX(plusTD), .minusRX(minusTD), .lineRX(lineRX), .dataRX(dataRX),
        .validRX(validRX), .clockRX(clockRX), .carrier(carrier));

    // ---------------------------------------------------------------- the MAC model
    typedef enum logic [2:0] {IDLE, PREAMBLE, DELIMITER, DATA, DONE} MacState;
    MacState                 macState;
    logic                    clockTXLast;
    logic                    riseTX;
    logic [3:0]              preambleSent;        // 0x5 nibbles put on TXD so far
    logic [COUNT_BITS-1:0]   sentCount;           // data nibbles put on TXD so far
    logic [3:0]              sent [MAX_DATA];     // and their values, in order
    assign riseTX = clockTX && !clockTXLast;

    always_ff @(posedge clk) begin
        if (!rstN) begin
            macState     <= IDLE;
            clockTXLast  <= 1'b1;                 // EthernetTX resets TX_CLK high: no rise until the first period ends
            enableTX     <= 1'b0;
            dataTX       <= '0;
            preambleSent <= '0;
            sentCount    <= '0;
            for (int k = 0; k < MAX_DATA; k++) sent[k] <= '0;
        end else begin
            clockTXLast <= clockTX;
            if (riseTX) begin
                unique case (macState)
                    IDLE: if (startIn) begin
                        macState     <= PREAMBLE;
                        enableTX     <= 1'b1;
                        dataTX       <= 4'h5;
                        preambleSent <= 4'd1;
                    end
                    PREAMBLE: if (32'(preambleSent) == 15 || (32'(preambleSent) >= MIN_PREAMBLE && delimiterIn)) begin
                        macState <= DELIMITER;
                        dataTX   <= 4'hD;                     // D5, bit 0 first: the 5 was the last preamble nibble
                    end else begin
                        dataTX       <= 4'h5;
                        preambleSent <= preambleSent + 1'b1;
                    end
                    DELIMITER, DATA: if (stopIn || 32'(sentCount) == MAX_DATA) begin
                        macState <= DONE;
                        enableTX <= 1'b0;
                    end else begin
                        macState                <= DATA;
                        dataTX                  <= nibbleIn;
                        for (int k = 0; k < MAX_DATA; k++)    // not sent[sentCount]: an index out of range
                            if (32'(sentCount) == k) sent[k] <= nibbleIn;   // would put x in the model
                        sentCount               <= sentCount + 1'b1;
                    end
                    DONE: ;
                    default: ;
                endcase
            end
        end
    end

    // clocks since the first data nibble went on TXD, and since TX_EN went low (saturating)
    logic [11:0] sinceData, sinceDone;
    always_ff @(posedge clk) begin
        if (!rstN) begin
            sinceData <= '0;
            sinceDone <= '0;
        end else begin
            if (sentCount != '0 && sinceData != '1) sinceData <= sinceData + 1'b1;
            if (macState == DONE && sinceDone != '1) sinceDone <= sinceDone + 1'b1;
        end
    end

    // ---------------------------------------------------------------- the scoreboard on RX_CLK
    logic                  clockRXLast, riseRX;
    logic [COUNT_BITS-1:0] receivedCount;         // data nibbles that came out
    logic                  endSeen;               // the rise with RX_DV = 0 has come
    logic [3:0]            expected;              // the nibble that should come out next
    assign riseRX = clockRX && !clockRXLast;
    always_comb begin
        expected = '0;
        for (int k = 0; k < MAX_DATA; k++)
            if (32'(receivedCount) == k) expected = sent[k];
    end
    always_ff @(posedge clk) begin
        if (!rstN) begin
            clockRXLast   <= 1'b0;
            receivedCount <= '0;
            endSeen       <= 1'b0;
        end else begin
            clockRXLast <= clockRX;
            if (riseRX && validRX && receivedCount != '1) receivedCount <= receivedCount + 1'b1;
            if (riseRX && !validRX)                        endSeen       <= 1'b1;
        end
    end

    always_comb begin
        if (pastValid && rstN) begin
            if (riseRX) assert (!endSeen);                                    // nothing after the end
            if (riseRX && validRX) begin
                assert (receivedCount < sentCount);                           // a nibble that was sent, not yet out
                assert (dataRX == expected);                                  // the next one, unchanged
            end
            if (riseRX && !validRX) begin
                assert (macState == DONE);                                    // the frame has ended at the MAC
                assert (receivedCount == sentCount);                          // and all of it came out
            end
            if (receivedCount < sentCount)
                assert (32'(sinceData) <= DATA_LATENCY + CLOCKS_PER_NIBBLE * 32'(receivedCount));
            if (macState == DONE && !endSeen)
                assert (32'(sinceDone) <= END_LATENCY);
        end
    end

    // ---------------------------------------------------------------- reachability
    always_comb begin
        if (pastValid && rstN) begin
            cover (endSeen && 32'(receivedCount) == MAX_DATA);                // a whole frame of MAX_DATA nibbles
            cover (endSeen && receivedCount == '0);                           // a frame with no data
            cover (endSeen && transmitter.pulseNLP);                          // a link pulse after the frame
        end
    end
endmodule
