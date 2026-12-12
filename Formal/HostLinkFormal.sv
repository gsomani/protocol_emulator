// Formal check of the host link's receive side: FrameParser, and the ProgramLoader and DataPush that act on its frames, fed by a free
// byte stream (anything a host or line noise can send).
//
// 1. FrameParser against a reference model of the frame format (A5 5A type len payload checksum, see FrameParser.sv; types 01 load,
//    02 data, 03 IRQ flags, each + 10h for engine 1), written from the format: every clock its events (frameStart, payloadValid with
//    index and byte, endOk, endBad with the status code) are the ones the model predicts for the bytes so far, including a bad type, a
//    bad length, a bad checksum and the time-out, and the frame fields (type, engine, length) are right and stay put while the frame
//    lasts.
// 2. ProgramLoader: the settings and the program are written only while the engine is stopped, never in the clock before it starts (the
//    SRAM program memory needs that clock to read word 0, Formal/PioProgSramFormal.sv); run rises only when a load frame ends well (with
//    loadOk) and falls only when one starts; every byte lands where it belongs (scoreboard on one free word address and one setting).
// 3. DataPush: every word of a data frame goes into the staged TX FIFO the clock after its fourth byte (the frame's own word, never
//    into a full FIFO); exactly one `done` per data frame with the right status (5 stopped, 6 a word found no room, 0 committed);
//    a commit hands over exactly the frame's words, a refused or failed frame's words are dropped, and nothing waits between frames.
//
// Assumed: bytes at least GAP clocks apart (HostUartRx delivers one per ten bit times: hundreds of clocks). GAP = 2 is what (2) needs:
// with back-to-back bytes the last program word would be written in the very clock before the engine starts. With GAP = 1 (task deep, a
// bounded check deep enough for a load frame and then a data frame) that property and the induction invariants built on it are left out. The TX FIFO is a level
// counter that the engine pops at will. The parameters are scaled down (time-out, words per data frame, FIFO depth); a load frame keeps
// its real 43 setting bytes and up to 64 words.
`default_nettype none

module HostLinkFormal #(
    parameter int TIMEOUT_CLKS   = 5,
    parameter int MAX_DATA_WORDS = 2,
    parameter int DEPTH          = 4,      // TX FIFO depth
    parameter int GAP            = 2
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       byteValid,
    input  logic [7:0] byteData,
    input  logic       txPop,              // the engine takes a word from the TX FIFO (when there is one)
    input  logic       runEngine,          // which engine's frames the loader and the push act on: free, held
    input  logic [5:0] trackAddr,          // scoreboard: a program word address, free, held
    input  logic [5:0] trackCfg            // scoreboard: a setting byte number, free, held
);
    import HostProtocolPkg::*;

    // ---------------------------------------------------------------- the design
    ByteStreamIf bytes ();
    assign bytes.valid = byteValid;
    assign bytes.data  = byteData;
    FrameIf hostFrame ();
    FrameParser #(.TIMEOUT_CLKS(TIMEOUT_CLKS), .MAX_DATA_WORDS(MAX_DATA_WORDS)) parser (.clk, .rstN, .bytes(bytes), .frame(hostFrame));

    // the frames of one engine, as PioSlice passes them on
    logic mine;
    assign mine = (hostFrame.engine == runEngine);
    FrameIf frame ();
    assign frame.frameStart   = hostFrame.frameStart && mine;
    assign frame.frameType    = hostFrame.frameType;
    assign frame.engine       = hostFrame.engine;
    assign frame.frameLen     = hostFrame.frameLen;
    assign frame.payloadValid = hostFrame.payloadValid && mine;
    assign frame.payloadIdx   = hostFrame.payloadIdx;
    assign frame.payloadByte  = hostFrame.payloadByte;
    assign frame.endOk        = hostFrame.endOk && mine;
    assign frame.endBad       = hostFrame.endBad && mine;
    assign frame.status       = hostFrame.status;

    WritePortIf #(.ADDR_W(6), .DATA_W(8))  cfgWr ();
    WritePortIf #(.ADDR_W(6), .DATA_W(16)) progWr ();
    logic run, loadOk;
    ProgramLoader loader (.clk, .rstN, .frame(frame), .cfg(cfgWr), .ram(progWr), .run, .loadOk);

    TxPortIf    tx ();
    logic       done;
    logic [2:0] status;
    DataPush push (.clk, .rstN, .frame(frame), .run, .tx(tx), .done, .status);

    // the TX FIFO, STAGED as PioFifo: its level, the words waiting for a commit (DataPush writes them), popped by the engine
    logic [9:0] txLevel, txStaged;
    logic       txWr, txRd;
    assign tx.level = txLevel;
    assign tx.full  = (32'(txLevel) + 32'(txStaged) == DEPTH);
    assign txWr = tx.wrEn && !tx.full;
    assign txRd = txPop && txLevel != 0;
    always_ff @(posedge clk)
        if (!rstN) begin
            txLevel <= '0;  txStaged <= '0;
        end else if (tx.commit) begin
            txLevel <= txLevel + txStaged + 10'(txWr) - 10'(txRd);  txStaged <= '0;
        end else begin
            txLevel <= txLevel - 10'(txRd);  txStaged <= tx.drop ? '0 : txStaged + 10'(txWr);
        end

    // ---------------------------------------------------------------- assumptions
    logic pastValid = 1'b0;
    logic [3:0] sinceByte;                 // clocks since the last byte (saturating)
    logic [5:0] prevTrackAddr, prevTrackCfg;
    logic       prevRunEngine;
    always_ff @(posedge clk) begin
        pastValid     <= 1'b1;
        sinceByte     <= byteValid ? 4'd0 : (sinceByte == 4'd15 ? 4'd15 : sinceByte + 4'd1);
        prevTrackAddr <= trackAddr;  prevTrackCfg <= trackCfg;  prevRunEngine <= runEngine;
    end
    always_comb begin
        if (!pastValid) assume (!rstN);
        else assume (trackAddr == prevTrackAddr && trackCfg == prevTrackCfg && runEngine == prevRunEngine);
        if (pastValid && byteValid) assume (32'(sinceByte) + 1 >= GAP);
        assume (trackCfg < 6'(HEADER_BYTES));
    end

    // ================================================================ 1. FrameParser against the frame format
    // The model reads the same bytes and predicts the events of the next clock (the parser's outputs are registered).
    localparam int MAX_LOAD_WORDS = PioIsaPkg::PROG_WORDS;
    logic [1:0] hunt;                      // outside a frame: 0 idle, 1 after A5, 2 after A5 5A (the next byte is the type)
    logic       inFrame, lenSeen, mEngine;
    logic [7:0] mType, mLen, mSum;
    logic [8:0] mCount, mTotal;
    logic [$clog2(TIMEOUT_CLKS+2)-1:0] quiet;   // clocks without a byte since the last one, while a frame or its magic is under way
    logic       eStart, ePayload, eOk, eBad;
    logic [2:0] eStatus;
    logic [8:0] eIdx;
    logic [7:0] eByte;

    function automatic logic [7:0] maxLen(input logic [7:0] t);       // t without the engine bit
        return (t == 8'h01) ? 8'(MAX_LOAD_WORDS) : (t == 8'h03) ? 8'd1 : 8'(MAX_DATA_WORDS);
    endfunction

    function automatic logic typeOk(input logic [7:0] t);
        return t == 8'h01 || t == 8'h02 || t == 8'h03 || t == 8'h11 || t == 8'h12 || t == 8'h13;
    endfunction

    always_ff @(posedge clk) begin
        eStart <= 1'b0;  ePayload <= 1'b0;  eOk <= 1'b0;  eBad <= 1'b0;
        if (!rstN) begin
            hunt <= 2'd0;  inFrame <= 1'b0;  quiet <= '0;
        end else if (byteValid) begin
            quiet <= '0;
            if (!inFrame) begin
                case (hunt)
                    2'd2: begin                                // the type byte
                        hunt <= 2'd0;
                        if (typeOk(byteData)) begin
                            eStart <= 1'b1;  inFrame <= 1'b1;  lenSeen <= 1'b0;  mCount <= '0;
                            mSum <= byteData;  mType <= byteData & 8'hEF;  mEngine <= byteData[4];
                        end else begin
                            eBad <= 1'b1;  eStatus <= 3'd2;
                        end
                    end
                    2'd1:    hunt <= (byteData == 8'h5A) ? 2'd2 : (byteData == 8'hA5) ? 2'd1 : 2'd0;
                    default: hunt <= (byteData == 8'hA5) ? 2'd1 : 2'd0;
                endcase
            end else if (!lenSeen) begin                       // the length byte: 1 .. the most words of the type (an IRQ frame: 1)
                if (byteData >= 8'd1 && byteData <= maxLen(mType)) begin
                    lenSeen <= 1'b1;  mLen <= byteData;  mSum <= mSum + byteData;
                    mTotal  <= (mType == 8'h01) ? 9'(HEADER_BYTES) + 9'(2 * byteData) : 9'(4 * byteData);
                end else begin
                    eBad <= 1'b1;  eStatus <= 3'd3;  inFrame <= 1'b0;
                end
            end else if (mCount < mTotal) begin               // a payload byte
                ePayload <= 1'b1;  eIdx <= mCount;  eByte <= byteData;
                mCount <= mCount + 9'd1;  mSum <= mSum + byteData;
            end else begin                                     // the checksum: everything from the type on adds up to 0
                if (8'(mSum + byteData) == 8'd0) eOk <= 1'b1;
                else begin eBad <= 1'b1; eStatus <= 3'd1; end
                inFrame <= 1'b0;
            end
        end else if (inFrame || hunt != 2'd0) begin
            if (32'(quiet) == TIMEOUT_CLKS) begin             // the sender went quiet: give up (reported once the type byte was due)
                if (inFrame || hunt == 2'd2) begin eBad <= 1'b1; eStatus <= 3'd4; end
                inFrame <= 1'b0;  hunt <= 2'd0;  quiet <= '0;
            end else begin
                quiet <= quiet + 1'b1;
            end
        end
    end

    always_comb begin
        if (pastValid) begin
            assert (hostFrame.frameStart   == eStart);
            assert (hostFrame.payloadValid == ePayload);
            assert (hostFrame.endOk        == eOk);
            assert (hostFrame.endBad       == eBad);
            if (eBad)     assert (hostFrame.status == eStatus);
            if (eBad && eStatus == 3'd2) assert (!hostFrame.engine);           // a bad type is reported to engine 0
            if (ePayload) assert (hostFrame.payloadIdx == eIdx && hostFrame.payloadByte == eByte);
            // the frame's fields, from its start (type, engine) and its length byte on, until it ends
            if (eStart || (inFrame && rstN)) assert (hostFrame.frameType == mType && hostFrame.engine == mEngine);
            if (inFrame && lenSeen && rstN) assert (hostFrame.frameLen == mLen[6:0]);
            if (eOk) assert (hostFrame.frameType == mType && hostFrame.engine == mEngine && hostFrame.frameLen == mLen[6:0]);
        end
    end

    // parser induction invariants: its state (0 MAGIC0, 1 MAGIC1, 2 TYPE, 3 LEN, 4 PAYLOAD, 5 SUM) in terms of the model's
    always_comb begin
        if (pastValid && rstN) begin
            assert ((32'(parser.state) == 0)  == (!inFrame && hunt == 2'd0));
            assert ((32'(parser.state) == 1)  == (!inFrame && hunt == 2'd1));
            assert ((32'(parser.state) == 2)    == (!inFrame && hunt == 2'd2));
            assert ((32'(parser.state) == 3)     == (inFrame && !lenSeen));
            assert ((32'(parser.state) == 4) == (inFrame && lenSeen && mCount < mTotal));
            assert ((32'(parser.state) == 5)     == (inFrame && lenSeen && mCount == mTotal));
            assert (!hunt[0] || !hunt[1]);
            assert (!inFrame || hunt == 2'd0);
            // one event per clock (also a promise to the consumers), each with the model state it leaves behind
            assert (32'(eStart) + 32'(ePayload) + 32'(eOk) + 32'(eBad) <= 1);
            if (eStart)   assert (inFrame && !lenSeen);
            if (ePayload) assert (inFrame && lenSeen && mCount != 0 && eIdx == mCount - 9'd1);
            if (eOk || eBad) assert (!inFrame);
            if (32'(parser.state) != 0) assert (32'(parser.idleCnt) == 32'(quiet) && 32'(quiet) <= TIMEOUT_CLKS);
            if (inFrame) assert (parser.sum == mSum && (mType == 8'h01 || mType == 8'h02 || mType == 8'h03));
            if (!inFrame && hunt == 2'd2) assert (parser.sum == 8'd0);         // cleared by the 5A
            if (inFrame && !lenSeen) assert (mCount == 9'd0);
            if (inFrame && lenSeen) begin
                assert (parser.idx == mCount && parser.payloadTotal == mTotal && mCount <= mTotal);
                assert (mLen >= 8'd1 && mLen <= maxLen(mType));
                assert (mTotal == ((mType == 8'h01) ? 9'(HEADER_BYTES) + 9'(2 * mLen) : 9'(4 * mLen)));
            end
        end
    end

    // ================================================================ 2. ProgramLoader
    logic prevRun, prevProgWr, prevLoadStart, prevLoadOk, prevRstN;
    always_ff @(posedge clk) begin
        prevRstN      <= rstN;
        prevRun       <= run;
        prevProgWr    <= progWr.wrEn;
        prevLoadStart <= frame.frameStart && frame.frameType == TYPE_LOAD;
        prevLoadOk    <= frame.endOk && frame.frameType == TYPE_LOAD;
    end

    // scoreboards: the low byte of the tracked word, and whether its write and the tracked setting's write are due next clock
    logic [7:0]  trackLow, cfgByte;
    logic [15:0] wordData;
    logic        wordDue, cfgDue;
    logic [8:0]  wordIdx, cfgIdx;
    assign wordIdx = 9'(HEADER_BYTES) + {2'b0, trackAddr, 1'b0};
    assign cfgIdx  = 9'(trackCfg);
    always_ff @(posedge clk) begin
        wordDue <= 1'b0;  cfgDue <= 1'b0;
        if (rstN && frame.payloadValid && frame.frameType == TYPE_LOAD) begin
            if (frame.payloadIdx == wordIdx) trackLow <= frame.payloadByte;
            if (frame.payloadIdx == wordIdx + 9'd1) begin wordDue <= 1'b1; wordData <= {frame.payloadByte, trackLow}; end
            if (frame.payloadIdx == cfgIdx) begin cfgDue <= 1'b1; cfgByte <= frame.payloadByte; end
        end
    end

    always_comb begin
        if (pastValid && rstN) begin
            assert (!cfgWr.wrEn  || !run);                                  // written only while the engine is stopped
            assert (!progWr.wrEn || !run);
            if (run && !prevRun) assert (prevLoadOk && (GAP < 2 || !prevProgWr));   // starts after a good load frame, not right after a write
            assert (loadOk == (run && !prevRun));
            if (!run && prevRun && prevRstN) assert (prevLoadStart);                   // stops only when a load frame starts
            // every program word and setting byte goes where it belongs, and nowhere else
            if (wordDue) assert (progWr.wrEn && progWr.addr == trackAddr && progWr.data == wordData);
            if (progWr.wrEn && progWr.addr == trackAddr) assert (wordDue);
            if (cfgDue) assert (cfgWr.wrEn && cfgWr.addr == trackCfg && cfgWr.data == cfgByte);
            if (cfgWr.wrEn && cfgWr.addr == trackCfg) assert (cfgDue);

            // induction invariants: a load frame of this engine under way has stopped it; a write belongs to such a frame (its checksum byte
            // is at least GAP clocks after the last word's high byte, so the frame is still open when the word is written); the loader's
            // low byte is the tracked word's while its high byte is due
            if (inFrame && mType == 8'h01 && mEngine == runEngine && !eStart) assert (!run && !loadOk);   // (from the clock after its start)
            if (GAP >= 2 && (cfgWr.wrEn || progWr.wrEn)) assert (inFrame && mType == 8'h01 && mEngine == runEngine);
            if (inFrame && lenSeen && mType == 8'h01 && mEngine == runEngine && mCount == wordIdx + 9'd1 && !ePayload)
                assert (loader.lowByte == trackLow);
            if (GAP >= 2 && (wordDue || cfgDue)) assert (inFrame && mType == 8'h01 && mEngine == runEngine);
        end
    end

    // ================================================================ 3. DataPush
    // The model, from the frame events of this engine: a data word is written into the (staged) TX FIFO the clock after its
    // fourth byte, unless the FIFO is full then (the frame has overflowed); the clock after a data frame ends well, `done` with
    // status 5 if the engine is stopped, 6 if it overflowed, else 0 with a commit; the waiting words are dropped otherwise, and
    // after a frame that fails. A commit hands over exactly the frame's words, and nothing waits between frames.
    logic        wordEvt;
    assign wordEvt = frame.payloadValid && frame.frameType == TYPE_DATA && frame.payloadIdx[1:0] == 2'd3;
    logic [23:0] curLow;                   // bytes 0 to 2 of the word being received
    logic        mOverflow, expWr, expDone, expBadDrop;
    logic [2:0]  expStatus;
    logic [31:0] expData;
    logic [6:0]  lenAtEnd;
    logic [9:0]  mWritten;                 // words written since the last commit or drop
    logic        dataFrame;                // the model is in (or has just ended well) a data frame of this engine
    logic [8:0]  gotBytes;                 // payload bytes DataPush has seen
    assign gotBytes = mCount - 9'(ePayload);
    assign dataFrame = lenSeen && mType == 8'h02 && mEngine == runEngine && (inFrame || eOk);
    always_ff @(posedge clk) begin
        if (frame.payloadValid && frame.frameType == TYPE_DATA)
            case (frame.payloadIdx[1:0])
                2'd0: curLow[7:0]   <= frame.payloadByte;
                2'd1: curLow[15:8]  <= frame.payloadByte;
                2'd2: curLow[23:16] <= frame.payloadByte;
                default: ;
            endcase
        expData  <= {frame.payloadByte, curLow};
        lenAtEnd <= frame.frameLen;
        if (!rstN) begin
            mOverflow <= 1'b0;  expWr <= 1'b0;  expDone <= 1'b0;  expBadDrop <= 1'b0;  mWritten <= '0;
        end else begin
            if (frame.frameStart) mOverflow <= 1'b0;
            if (wordEvt && tx.full) mOverflow <= 1'b1;
            expWr      <= wordEvt && !tx.full;
            expDone    <= frame.endOk && frame.frameType == TYPE_DATA;
            expStatus  <= !run ? STATUS_NOT_RUNNING : (mOverflow || (wordEvt && tx.full)) ? STATUS_TX_FULL : 3'd0;
            expBadDrop <= frame.endBad;
            mWritten   <= (tx.commit || tx.drop) ? '0 : mWritten + 10'(txWr);
        end
    end

    always_comb begin
        if (pastValid && rstN) begin
            assert (tx.wrEn == expWr);                                           // a word for each fourth byte that fits
            if (tx.wrEn) assert (tx.wrData == expData && !tx.full);              // the frame's word, never into a full FIFO
            assert (done == expDone);                                            // one `done` per data frame that ends well
            if (done) assert (status == expStatus);
            assert (tx.commit == (expDone && expStatus == 3'd0));
            assert (tx.drop == ((expDone && expStatus != 3'd0) || expBadDrop));
            if (tx.commit) assert (txStaged == 10'(lenAtEnd));                   // the whole frame, and only it
            if (frame.frameStart) assert (txStaged == '0);                       // nothing waits from an earlier frame

            // induction invariants: the waiting words in terms of the model
            assert (txStaged == mWritten);
            assert (32'(txLevel) + 32'(txStaged) <= DEPTH);
            assert (push.overflow == mOverflow);
            if (dataFrame && !mOverflow)                                          // every completed word written, or on its way
                assert (32'(mWritten) + 32'(expWr) + 32'(wordEvt) == 32'(mCount >> 2));
            if (dataFrame && mOverflow) assert (32'(mWritten) + 32'(expWr) + 32'(wordEvt) <= 32'(mCount >> 2));
            if (dataFrame && inFrame) assert (mCount <= 9'(4 * MAX_DATA_WORDS));
            if (!dataFrame && !expDone && !expBadDrop && !eBad && !expWr) assert (mWritten == '0);
            if (expDone || expBadDrop) assert (!expWr && !wordEvt);
            if (dataFrame && inFrame && lenSeen)                                 // the bytes of the word under way (the model counts a byte a clock ahead)
                for (int k = 0; k < 3; k++) if (32'(gotBytes[1:0]) > k) assert (push.low[8 * k +: 8] == curLow[8 * k +: 8]);
            if (GAP >= 2 && (expDone || expBadDrop)) assert (!inFrame && hunt != 2'd2);   // the next frame has not started
        end
    end

    // ---------------------------------------------------------------- reachability
    always_comb begin
        cover (pastValid && eOk && mType == 8'h02);                              // a data frame ends well
        cover (pastValid && tx.commit && txStaged == 10'(MAX_DATA_WORDS));      // and is handed over whole
        cover (pastValid && eOk && mType == 8'h03);                              // an IRQ frame ends well
        cover (pastValid && eBad && eStatus == 3'd4);                            // a time-out
        cover (pastValid && eBad && eStatus == 3'd1);                            // a bad checksum
    end
endmodule
