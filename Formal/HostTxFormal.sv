// Formal check of the host link's transmit side: HostResponder, the frames it sends back to the host (see HostResponder.sv for the format).
//
// The byte sink is free: `ready` is any sequence (HostUartTx is one of them, see HostUartTxFormal.sv), so the checks hold whatever the
// UART does. The two RX FIFOs are models (a level and word numbers, pushed by free inputs, popped by the responder) whose words are free,
// except for one tracked word. A reader model parses the bytes the sink takes, and checks:
//
// 1. Format: every frame is A5 5A type len payload checksum, with type 81 / 91 (acknowledgement, len 1, status byte) or 82 / 92 (RX data,
//    len 1 .. MAX_WORDS, 4 x len bytes), and a checksum that makes the bytes from the type on add up to 0. Nothing but whole frames.
// 2. Acknowledgements: each request is sent exactly once, with its status and engine, and none is made up.
// 3. RX data: the words of each engine go out in FIFO order, each exactly once, unchanged (scoreboard on one free word number of one free
//    engine); a FIFO is popped only for the word about to be sent, never when empty, and a frame announces no more words than are queued.
// 4. Order: an acknowledgement waiting when a frame ends is the next frame (data never overtakes it by more than the frame already under
//    way); when a data frame of one engine ends and the other engine has words, the next data frame is the other engine's.
// 5. Handshake: a byte on offer stays on offer, unchanged, until the sink takes it.
//
// Assumed: a new acknowledgement is requested only when none is waiting (the host waits for each acknowledgement before sending the next
// frame; HostResponder holds one request while another frame is being sent, a second one would overwrite it). The FIFO depth and the
// words per frame are scaled down (parameters).
//
// Proved without a bound (k-induction): the invariants relating the responder's registers to the reader model are below.
`default_nettype none

module HostTxFormal #(
    parameter int MAX_WORDS = 2,           // words in an RX frame
    parameter int DEPTH     = 4,           // RX FIFO depth
    parameter int CNT_W     = 4            // word numbers, modulo 2^CNT_W (more than twice DEPTH)
) (
    input  logic                 clk,
    input  logic                 rstN,
    input  logic                 ackValid,
    input  logic [2:0]           ackStatus,
    input  logic                 ackEngine,
    input  logic [1:0]           push,         // a word into engine e's RX FIFO (taken when there is room)
    input  logic [31:0]          rdData0,      // the oldest word of each FIFO: free, except for the tracked word
    input  logic [31:0]          rdData1,
    input  logic                 txReady,      // the sink
    input  logic                 trackEngine,  // scoreboard: engine, word number and value, free, held
    input  logic [CNT_W-1:0]     trackWord,
    input  logic [31:0]          trackData
);
    import HostProtocolPkg::*;

    // ---------------------------------------------------------------- the design and its FIFOs
    RxPortIf rx0 (), rx1 ();
    ByteStreamIf out ();
    assign out.ready = txReady;
    HostResponder #(.MAX_WORDS(MAX_WORDS)) dut (.clk, .rstN, .ackValid, .ackStatus, .ackEngine, .rx0(rx0), .rx1(rx1), .out(out));

    logic [9:0]       lvl [2];             // words queued
    logic [CNT_W-1:0] pc  [2];             // words pushed, popped (word numbers, wrapping)
    logic [CNT_W-1:0] oc  [2];
    logic [1:0]       rdEn, pushOk;
    assign rdEn = {rx1.rdEn, rx0.rdEn};
    always_comb for (int e = 0; e < 2; e++) pushOk[e] = push[e] && lvl[e] != 10'(DEPTH);
    assign rx0.empty  = (lvl[0] == 0);
    assign rx1.empty  = (lvl[1] == 0);
    assign rx0.level  = lvl[0];
    assign rx1.level  = lvl[1];
    assign rx0.rdData = rdData0;
    assign rx1.rdData = rdData1;
    always_ff @(posedge clk)
        for (int e = 0; e < 2; e++)
            if (!rstN) begin
                lvl[e] <= '0;  pc[e] <= '0;  oc[e] <= '0;
            end else begin
                lvl[e] <= lvl[e] + 10'(pushOk[e]) - 10'(rdEn[e] && lvl[e] != 0);
                if (pushOk[e]) pc[e] <= pc[e] + 1'b1;
                if (rdEn[e])   oc[e] <= oc[e] + 1'b1;
            end

    // ---------------------------------------------------------------- the reader model
    // mState: the byte expected next (0 A5, 1 5A, 2 type, 3 len, 4 payload, 5 checksum)
    logic       pastValid = 1'b0;
    logic [2:0] mState;
    logic       mAck, mEng;
    logic [6:0] mLen;
    logic [7:0] mSum;
    logic [8:0] mCnt;                      // payload bytes taken so far
    logic [6:0] mPops;                     // words popped for this frame
    logic [CNT_W-1:0] sent [2];            // words of each engine sent whole
    logic       acc;
    logic [7:0] b;
    assign acc = out.valid && out.ready;
    assign b   = out.data;

    // acknowledgements requested and not yet sent (their type byte not yet taken), and the one being sent
    logic [1:0] waiting;
    logic [2:0] wStatus, expStatus;
    logic       wEngine;
    // order: an acknowledgement due next, the engine whose data is due next, data frames begun while an acknowledgement waits
    logic       ackDue, fairDue, fairEng;
    logic [1:0] overtaken;

    logic       ackType, rxType;
    assign ackType = (b == TYPE_ACK) || (b == (TYPE_ACK | TYPE_ENGINE1));
    assign rxType  = (b == TYPE_RX)  || (b == (TYPE_RX  | TYPE_ENGINE1));

    // the tracked word's byte k, and whether the payload byte on offer belongs to it
    logic       trackByte;
    assign trackByte = !mAck && mEng == trackEngine && sent[mEng] == trackWord;

    always_ff @(posedge clk) begin
        pastValid <= 1'b1;
        if (!rstN) begin
            mState <= 3'd0;  waiting <= 2'd0;  ackDue <= 1'b0;  fairDue <= 1'b0;  overtaken <= 2'd0;
            sent[0] <= '0;  sent[1] <= '0;
        end else begin
            if (ackValid) begin waiting <= waiting + 2'd1; wStatus <= ackStatus; wEngine <= ackEngine; end
            for (int e = 0; e < 2; e++) if (rdEn[e]) mPops <= mPops + 7'd1;
            if (acc) begin
                case (mState)
                    3'd0: mState <= 3'd1;
                    3'd1: mState <= 3'd2;
                    3'd2: begin
                        mState <= 3'd3;  mAck <= ackType;  mEng <= b[4];  mSum <= b;  mCnt <= '0;  mPops <= '0;
                        ackDue <= 1'b0;
                        if (ackType) begin
                            expStatus <= wStatus;
                            waiting   <= waiting - 2'd1 + 2'(ackValid);
                            overtaken <= 2'd0;
                        end else begin
                            if (waiting != 0) overtaken <= overtaken + 2'd1;
                            fairDue <= 1'b0;
                        end
                    end
                    3'd3: begin mState <= 3'd4;  mLen <= b[6:0];  mSum <= mSum + b; end
                    3'd4: begin
                        mSum <= mSum + b;  mCnt <= mCnt + 9'd1;
                        if (mAck || mCnt + 9'd1 == {mLen, 2'b00}) mState <= 3'd5;
                        if (!mAck && mCnt[1:0] == 2'b11) sent[mEng] <= sent[mEng] + 1'b1;
                    end
                    default: begin                                       // the checksum: the frame is over
                        mState <= 3'd0;
                        ackDue <= (waiting != 0) || ackValid;
                        if (!mAck) begin fairDue <= (lvl[!mEng] != 0);  fairEng <= !mEng; end
                    end
                endcase
            end
        end
    end

    // ---------------------------------------------------------------- assumptions
    logic             prevTrackEngine;
    logic [CNT_W-1:0] prevTrackWord;
    logic [31:0]      prevTrackData;
    always_ff @(posedge clk) begin prevTrackEngine <= trackEngine; prevTrackWord <= trackWord; prevTrackData <= trackData; end
    always_comb begin
        if (!pastValid) assume (!rstN);
        else assume (trackEngine == prevTrackEngine && trackWord == prevTrackWord && trackData == prevTrackData);
        if (pastValid && rstN && ackValid) assume (waiting == 2'd0);
        // the FIFO shows the tracked word when it is the oldest
        if (trackEngine == 1'b0 && lvl[0] != 0 && oc[0] == trackWord) assume (rdData0 == trackData);
        if (trackEngine == 1'b1 && lvl[1] != 0 && oc[1] == trackWord) assume (rdData1 == trackData);
    end

    // ---------------------------------------------------------------- the checks
    logic       prevValid, prevAcc, prevRstN;
    logic [7:0] prevData;
    always_ff @(posedge clk) begin prevValid <= out.valid; prevAcc <= acc; prevData <= out.data; prevRstN <= rstN; end

    always_comb begin
        if (pastValid && rstN) begin
            // 1. format, 2. acknowledgements, 3. data
            if (acc) begin
                case (mState)
                    3'd0: assert (b == MAGIC0);
                    3'd1: assert (b == MAGIC1);
                    3'd2: begin
                        assert (ackType || rxType);
                        if (ackType) assert (waiting != 0 && b[4] == wEngine);            // a request is answered, with its engine
                        if (ackDue)  assert (ackType);                                    // 4. a waiting acknowledgement goes next
                        if (rxType && waiting != 0) assert (overtaken == 2'd0);          // ... overtaken by at most one data frame
                        if (rxType && fairDue) assert (b[4] == fairEng);                  // 4. the other engine's data goes next
                    end
                    3'd3: if (mAck) assert (b == 8'h01);
                          else      assert (b >= 8'd1 && b <= 8'(MAX_WORDS) && 10'(b) <= lvl[mEng]);
                    3'd4: if (mAck) assert (b == {5'b0, expStatus});
                          else if (trackByte) assert (b == trackData[8 * mCnt[1:0] +: 8]);
                    default: begin
                        assert (8'(mSum + b) == 8'd0);
                        if (!mAck) assert (mPops == mLen);                                // every word announced was popped
                    end
                endcase
            end
            // 3. pops: only for the next word of the data frame under way, from a FIFO that has it
            assert (!(rdEn[0] && rdEn[1]));
            for (int e = 0; e < 2; e++)
                if (rdEn[e]) assert (lvl[e] != 0 && mState == 3'd4 && !mAck && mEng == 1'(e) && mCnt[1:0] == 2'b00
                                     && 9'(mPops) == (mCnt >> 2) && 7'(mCnt >> 2) < mLen && oc[e] == sent[e]);
            // 5. handshake
            if (prevRstN && prevValid && !prevAcc) assert (out.valid && out.data == prevData);
        end
    end

    // ---------------------------------------------------------------- induction invariants
    // the responder's state (0 IDLE, 1 ACK, 2 HDR, 3 LOAD, 4 WORD, 5 SUM) against the reader's
    logic [2:0] st, idx;
    assign st  = 3'(dut.state);
    assign idx = dut.idx;
    always_comb begin
        if (pastValid && rstN) begin
            assert (st <= 3'd5);
            assert (waiting <= 2'd1 && overtaken <= 2'd1);
            assert (lvl[0] <= 10'(DEPTH) && lvl[1] <= 10'(DEPTH));
            assert (pc[0] - oc[0] == CNT_W'(lvl[0]) && pc[1] - oc[1] == CNT_W'(lvl[1]));
            // where the reader is, for each responder state
            if (st == 3'd0) assert (mState == 3'd0);
            if (st == 3'd1) assert (idx <= 3'd5 && mState == idx);
            if (st == 3'd2) assert (idx <= 3'd3 && mState == idx);
            if (st == 3'd3) assert (mState == 3'd4 && mCnt[1:0] == 2'b00 && 7'(mCnt >> 2) < mLen && 9'(mPops) == (mCnt >> 2));
            if (st == 3'd4) assert (mState == 3'd4 && 2'(idx) == mCnt[1:0] && idx <= 3'd3 && 9'(mPops) == (mCnt >> 2) + 9'd1
                                    && 7'(mCnt >> 2) < mLen);
            if (st == 3'd5) assert (mState == 3'd5 && !mAck && mPops == mLen);
            if (st == 3'd1 && mState >= 3'd3) assert (mAck && mEng == dut.curEngine && expStatus == dut.curStatus);
            if (st == 3'd1 && mState == 3'd4) assert (mCnt == 9'd0 && mSum == dut.typeAck + 8'h01);
            if (st == 3'd1 && mState == 3'd5) assert (mSum == dut.typeAck + 8'h01 + {5'b0, dut.curStatus});
            if (st >= 3'd2 && mState >= 3'd3) assert (!mAck && mEng == dut.curEngine);
            if (st >= 3'd2 && mState >= 3'd4) assert (mLen == dut.n);
            if (st >= 3'd2) assert (dut.lastData == dut.curEngine);
            if (st == 3'd2) assert (dut.n >= 7'd1 && dut.n <= 7'(MAX_WORDS) && 10'(dut.n) <= lvl[dut.curEngine]
                                    && dut.sum == dut.typeRx + {1'b0, dut.n} && dut.lastData == dut.curEngine);
            if (st == 3'd2 && mState == 3'd3) assert (mSum == dut.typeRx);
            if (st == 3'd1 && mState == 3'd3) assert (mSum == dut.typeAck);
            if (st == 3'd2 && mState == 3'd4) assert (mSum == dut.sum && mCnt == 9'd0 && mPops == 7'd0);
            if (st >= 3'd3) assert (mSum == dut.sum && dut.wordsLeft == mLen - 7'(mCnt >> 2));
            if (mState >= 3'd4 && !mAck) assert (32'(lvl[mEng]) + 32'(mPops) >= 32'(mLen) && mLen >= 7'd1 && mLen <= 7'(MAX_WORDS)
                                                 && 9'(mPops) <= (mCnt >> 2) + 9'd1);
            if (mState == 3'd5 && mAck) assert (mCnt == 9'd1);
            if (mState == 3'd5 && !mAck) assert (mCnt == {mLen, 2'b00});
            if (mState == 3'd3) assert (mCnt == 9'd0 && mPops == 7'd0);
            if (mState == 3'd4 && mAck) assert (mCnt == 9'd0);
            // the words: popped one ahead of the one being sent; the word register holds it
            for (int e = 0; e < 2; e++)
                if (!(st == 3'd4 && dut.curEngine == 1'(e))) assert (oc[e] == sent[e]);
                else assert (oc[e] == sent[e] + 1'b1);
            if (st == 3'd4 && trackByte) assert (dut.wordReg == trackData);
            // acknowledgements: the waiting one is held (pending, or taken into the ACK state before its type byte)
            if (waiting == 0) assert (!dut.ackPending && !(st == 3'd1 && mState <= 3'd2));
            if (waiting != 0) begin
                assert (dut.ackPending != (st == 3'd1 && mState <= 3'd2));
                if (dut.ackPending) assert (dut.pendingStatus == wStatus && dut.pendingEngine == wEngine);
                else                assert (dut.curStatus == wStatus && dut.curEngine == wEngine);
                if (st == 3'd2 && mState <= 3'd2) assert (overtaken == 2'd0);
            end
            if (overtaken != 0) assert (waiting != 0 && !(st == 3'd2 && mState <= 3'd2));
            if (ackDue) assert (waiting != 0 && (st == 3'd0 || (st == 3'd1 && mState <= 3'd2)));
            if (fairDue && !(st == 3'd2 && mState <= 3'd2)) assert (dut.lastData == !fairEng);   // (a data frame chosen: its engine)
            if (fairDue) assert (lvl[fairEng] != 0);
            if (fairDue && st == 3'd2 && mState <= 3'd2) assert (dut.curEngine == fairEng);
            if (st == 3'd0) assert (out.valid == 1'b0);
            if (st == 3'd3) assert (!out.valid);
        end
    end

    // ---------------------------------------------------------------- reachability
    always_comb begin
        cover (pastValid && rstN && acc && mState == 3'd5 && !mAck && mLen == 7'(MAX_WORDS));               // a full data frame
        cover (pastValid && rstN && acc && mState == 3'd5 && mAck && waiting != 0);                        // an acknowledgement while one waits
        cover (pastValid && rstN && acc && mState == 3'd2 && rxType && fairDue);                           // data alternating between engines
        cover (pastValid && rstN && acc && mState == 3'd2 && ackType && ackDue && overtaken != 0);         // an acknowledgement after a data frame
    end
endmodule
