// A recorder of the Ethernet line and the RMII around the Dock's RTL8201F, for reference data: at 120 MHz, the four
// wires tapped under its jack J9 (the PHY's transmit pair, pins 1 and 2, and its receive pair, pins 3 and 6, each as
// an ordinary input) and its RMII (TX_EN, TXD, CRS_DV, RXD), into block RAM; read out afterwards over the host link by
// a PIO engine (EthRecRead.pio).
//
// A sample is 10 bits, bit 0 first: RXD0, RXD1, CRS_DV, TXD0, TXD1, TX_EN, RX- (J9 pin 6), RX+ (pin 3), TX- (pin 2),
// TX+ (pin 1); every input through two flops first. The RAM holds runs: a word is {sample[9:0], run[5:0]}, the sample
// and for how many clocks it held (1 to 63; a longer one goes on in the next word). A Manchester line changes every
// 6 or 12 clocks, so a word covers a few clocks while a frame goes by and 63 clocks while nothing happens.
//
// Arming (a rise of `arm`) starts over: the words go round the RAM until a trigger, a rise of TX_EN or of CRS_DV
// (whichever `triggerEnable` allows at the rise of `arm`: bit 0 TX_EN, bit 1 CRS_DV), then DEPTH - PRE_WORDS more are written and the
// recording stops. So it keeps up to PRE_WORDS words before the trigger. `done` (27 MHz domain) then stays high until
// the next arming.
//
// The read side (27 MHz, the engines' domain) is a stream of bytes, one per rise of `next`, from the first after
// arming: an 8-byte header, then the words, oldest first, low byte first, then zeros up to a multiple of 4 bytes.
// `more` is low once the stream is over. The header: bytes 0-1 0x5245 ("ER"), 2-3 the number of words N, 4-5 the
// index of the word that starts with the trigger, 6 DEPTH_LOG2, 7 flags (bit 0 the RAM went round before the trigger,
// bit 1 TX_EN triggered, bit 2 CRS_DV triggered). `readByte` follows `next` within 3 clocks.
`default_nettype none

module EthRecorder #(
    parameter int DEPTH_LOG2 = 15,                // 32768 words, 32 block RAMs
    parameter int PRE_WORDS  = 2048
) (
    input  logic       clk120,
    input  logic       rst120N,
    input  logic [3:0] taps,                      // {TX+, TX-, RX+, RX-}, asynchronous
    input  logic [2:0] rmiiTX,                    // {TX_EN, TXD1, TXD0}, REF_CLK domain
    input  logic [2:0] rmiiRX,                    // {CRS_DV, RXD1, RXD0}, REF_CLK domain
    input  logic       clk,                       // 27 MHz
    input  logic       rstN,
    input  logic       arm,                       // a rise starts a recording
    input  logic [1:0] triggerEnable,             // bit 0 TX_EN, bit 1 CRS_DV; taken at the rise of arm
    input  logic       next,                      // a rise: the next byte
    output logic       done,
    output logic       more,
    output logic [7:0] readByte
);
    localparam int DEPTH       = 1 << DEPTH_LOG2;
    localparam int RUN_MAX     = 63;
    localparam int POST_WORDS  = DEPTH - PRE_WORDS;
    localparam int INDEX_BITS  = DEPTH_LOG2 + 2;  // bytes of the stream: 8 + 2 * DEPTH
    localparam logic [15:0] MAGIC = 16'h5245;

    typedef logic [DEPTH_LOG2-1:0] addr_t;

    // ------------------------------------------------------------------ 120 MHz: the recording
    logic [9:0] sync0, sync1;
    always_ff @(posedge clk120) begin
        sync0 <= {taps, rmiiTX, rmiiRX};
        sync1 <= sync0;
    end
    logic [1:0] armLast;                          // arm in the 27 MHz domain (below)
    logic [1:0] enableHeld;                       // triggerEnable at the rise of arm (27 MHz domain)
    logic [2:0] armSync;                          // arm and its edge
    logic [1:0] enable0, enable;
    always_ff @(posedge clk120) begin
        armSync <= {armSync[1:0], armLast[0]};        // from the flop in the 27 MHz domain below
        enable0 <= enableHeld;
        enable  <= enable0;
    end

    typedef enum logic [1:0] {ST_IDLE, ST_PRE, ST_POST, ST_DONE} state_e;
    state_e                state;
    logic [9:0]            value;                 // the sample of the run being counted
    logic [5:0]            run;
    addr_t                 writeAddr, triggerAddr;
    logic                  wrapped;               // writeAddr has gone round
    logic [DEPTH_LOG2:0]   postLeft;
    logic                  firedTX, firedRX;
    logic                  emit, triggerTX, triggerRX;
    logic [15:0]           ram [DEPTH];

    assign emit      = sync1 != value || run == 6'(RUN_MAX);
    assign triggerTX = enable[0] && sync1[5] && !value[5];
    assign triggerRX = enable[1] && sync1[2] && !value[2];

    // the write a clock later, from flops: the RAM is 32 blocks spread over the chip, and the compare that makes `emit`
    // and the route to the farthest block do not both fit in a clock (8.3 ns)
    logic        writeEnable;
    addr_t       writeAt;
    logic [15:0] writeData;
    always_ff @(posedge clk120) begin
        writeEnable <= (state == ST_PRE || state == ST_POST) && emit;
        writeAt     <= writeAddr;
        writeData   <= {value, run};
        if (writeEnable) ram[writeAt] <= writeData;
    end

    always_ff @(posedge clk120) begin
        if (!rst120N) begin
            state     <= ST_IDLE;
            value     <= '0;
            run       <= '0;
            writeAddr <= '0;
            wrapped   <= 1'b0;
            postLeft  <= '0;
            firedTX   <= 1'b0;
            firedRX   <= 1'b0;
            triggerAddr <= '0;
        end else if (armSync[2:1] == 2'b01) begin
            state     <= ST_PRE;
            value     <= sync1;
            run       <= 6'd1;
            writeAddr <= '0;
            wrapped   <= 1'b0;
            firedTX   <= 1'b0;
            firedRX   <= 1'b0;
        end else if (state == ST_PRE || state == ST_POST) begin
            if (emit) begin
                value     <= sync1;
                run       <= 6'd1;
                writeAddr <= writeAddr + 1'b1;
                if (writeAddr == addr_t'(DEPTH - 1)) wrapped <= 1'b1;
            end else begin
                run <= run + 1'b1;
            end
            if (state == ST_PRE && (triggerTX || triggerRX)) begin
                // the sample changed, so this clock writes a word: the trigger's run starts the next one
                state       <= ST_POST;
                triggerAddr <= writeAddr + 1'b1;
                postLeft    <= (DEPTH_LOG2 + 1)'(POST_WORDS);
                firedTX     <= triggerTX;
                firedRX     <= triggerRX;
            end else if (state == ST_POST && emit) begin
                postLeft <= postLeft - 1'b1;
                if (postLeft == 1) state <= ST_DONE;
            end
        end
    end

    // ------------------------------------------------------------------ 27 MHz: the stream
    // done crosses through two flops. After an arming it counts only once it has been seen low (the recording that
    // went before keeps it high for a few clocks). Everything else the read side uses is held from the 120 MHz side's
    // ST_DONE until the next arming.
    logic [1:0] doneSync;
    logic       stale;
    always_ff @(posedge clk) begin
        doneSync <= {doneSync[0], state == ST_DONE};
        armLast  <= {armLast[0], arm};
        if (armLast == 2'b01) enableHeld <= triggerEnable;
        if (!rstN)                    stale <= 1'b0;
        else if (armLast == 2'b01)    stale <= 1'b1;
        else if (!doneSync[1])        stale <= 1'b0;
    end
    assign done = doneSync[1] && !stale;

    // the words: N, the oldest one's address, the trigger's index among them
    logic [DEPTH_LOG2:0]   words;
    addr_t                 first, triggerIndex;
    assign words        = wrapped ? (DEPTH_LOG2 + 1)'(DEPTH) : {1'b0, writeAddr};
    assign first        = wrapped ? writeAddr : '0;
    assign triggerIndex = triggerAddr - first;

    logic [INDEX_BITS-1:0] index, streamBytes;     // the byte being read; the stream's length (a multiple of 4)
    logic [INDEX_BITS-1:0] wordBytes;
    assign wordBytes   = INDEX_BITS'(words) << 1;
    assign streamBytes = (wordBytes + INDEX_BITS'(8 + 3)) & ~INDEX_BITS'(3);

    logic [1:0] nextLast;
    always_ff @(posedge clk) begin
        nextLast <= {nextLast[0], next};
        if (!rstN || !done)              index <= '0;
        else if (nextLast == 2'b01)      index <= index + 1'b1;
    end

    // a word from the RAM a clock after its address, then the byte a clock later
    logic [INDEX_BITS-1:0] dataIndex;
    addr_t                 readAddr;
    logic [15:0]           readWord;
    logic [7:0]            header;
    logic [INDEX_BITS-1:0] indexLast;              // the index readWord belongs to
    assign dataIndex = index - INDEX_BITS'(8);
    assign readAddr  = first + addr_t'(dataIndex >> 1);
    always_ff @(posedge clk) readWord <= ram[readAddr];

    always_comb begin
        case (indexLast[2:0])
            3'd0:    header = MAGIC[7:0];
            3'd1:    header = MAGIC[15:8];
            3'd2:    header = words[7:0];
            3'd3:    header = 8'(words >> 8);
            3'd4:    header = 8'(triggerIndex);
            3'd5:    header = 8'(triggerIndex >> 8);
            3'd6:    header = 8'(DEPTH_LOG2);
            default: header = {5'b0, firedRX, firedTX, wrapped};
        endcase
    end
    always_ff @(posedge clk) begin
        indexLast <= index;
        if (indexLast < INDEX_BITS'(8))   readByte <= header;
        else if (indexLast < wordBytes + INDEX_BITS'(8)) readByte <= indexLast[0] ? readWord[15:8] : readWord[7:0];
        else                              readByte <= '0;
        more <= done && index < streamBytes;
    end
endmodule
