// Sends frames back to the host through HostUartTx:
//   acknowledgement  A5 5A 81 01 status checksum        (one per host frame)
//   RX data          A5 5A 82 n  <n x 4 bytes, LE>  checksum
// For engine 1 the type bytes are 91 and 92 (TYPE_ENGINE1 added); engine 0 frames are as above.
// The checksum makes the sum of every byte from the type through the checksum 0
// modulo 256. Status 0 = ok, 1..6 as FrameParser and DataPush report them.
//
// An acknowledgement goes out before any data. Data frames carry the words that
// are in the engine's RX FIFO when the frame starts (at most MAX_WORDS) and pop
// them as they are sent. When both engines have words the frames alternate between them. One acknowledgement can wait while another is being
// sent; a host that waits for each acknowledgement before sending the next
// frame never loses one.
`default_nettype none

module HostResponder #(
    parameter int MAX_WORDS = 8                // words in an RX frame (up to 64)
) (
    input  logic        clk,
    input  logic        rstN,
    // acknowledgement request
    input  logic        ackValid,
    input  logic [2:0]  ackStatus,
    input  logic        ackEngine,       // which engine's frame is acknowledged
    RxPortIf.consumer   rx0,             // RX FIFO of engine 0
    RxPortIf.consumer   rx1,             // RX FIFO of engine 1
    ByteStreamIf.source out              // to HostUartTx
);
    import HostProtocolPkg::*;
    logic [7:0] txByte;
    logic       txValid, txReady;
    assign out.data  = txByte;
    assign out.valid = txValid;
    assign txReady   = out.ready;

    typedef enum logic [2:0] {ST_IDLE, ST_ACK, ST_HDR, ST_LOAD, ST_WORD, ST_SUM} state_t;

    state_t      state;
    logic        ackPending;
    logic [2:0]  pendingStatus, curStatus;
    logic        pendingEngine, curEngine;        // the engine of the acknowledgement, and of the data frame being sent
    logic        lastData;                         // the engine whose data frame went out last: the other one goes first now
    logic [7:0]  typeAck, typeRx;
    logic [2:0]  idx;                   // byte index within the current part
    logic [6:0]  wordsLeft, n;
    logic [31:0] wordReg;
    logic [7:0]  sum;
    logic [6:0]  levelCapped;
    logic        accepted;

    logic        pickEngine;                       // the engine whose data goes next
    logic [9:0]  pickLevel;
    assign pickEngine  = rx0.empty ? 1'b1 : rx1.empty ? 1'b0 : !lastData;
    assign pickLevel   = pickEngine ? rx1.level : rx0.level;
    assign levelCapped = (pickLevel > 10'(MAX_WORDS)) ? 7'(MAX_WORDS) : 7'(pickLevel);
    assign accepted    = txValid && txReady;
    assign rx0.rdEn    = (state == ST_LOAD) && !curEngine;
    assign rx1.rdEn    = (state == ST_LOAD) && curEngine;
    assign typeAck     = TYPE_ACK | (curEngine ? TYPE_ENGINE1 : 8'h00);
    assign typeRx      = TYPE_RX  | (curEngine ? TYPE_ENGINE1 : 8'h00);

    // byte on offer in each state
    always_comb begin
        txValid = 1'b1;
        txByte  = 8'h00;
        case (state)
            ST_ACK:
                case (idx)
                    0:    txByte = MAGIC0;
                    1:    txByte = MAGIC1;
                    2:    txByte = typeAck;
                    3:    txByte = 8'h01;
                    4:    txByte = {5'(0), curStatus};
                    default: txByte = 0 - (typeAck + 8'h01 + {5'(0), curStatus});
                endcase
            ST_HDR:
                case (idx[1:0])
                    0:    txByte = MAGIC0;
                    1:    txByte = MAGIC1;
                    2:    txByte = typeRx;
                    default: txByte = {1'b0, n};
                endcase
            ST_WORD: txByte = wordReg[8 * idx[1:0] +: 8];
            ST_SUM:  txByte = 0 - sum;
            default: txValid = 1'b0;                 // idle and the one-clock FIFO pop
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rstN) begin
            state      <= ST_IDLE;
            ackPending <= 1'b0;
            idx        <= '0;           // not needed in RTL (a frame sets it first) but without it the gate-level run keeps it X:
                                        // its next-state logic reads itself, and 4-state gates cannot clear an X through that
        end else begin
            if (ackValid) begin
                ackPending    <= 1'b1;
                pendingStatus <= ackStatus;
                pendingEngine <= ackEngine;
            end

            case (state)
                ST_IDLE:
                    if (ackPending || ackValid) begin    // an acknowledgement requested now wins over data
                        curStatus  <= ackPending ? pendingStatus : ackStatus;
                        curEngine  <= ackPending ? pendingEngine : ackEngine;
                        ackPending <= ackPending && ackValid;   // a second request stays pending
                        idx        <= 0;
                        state      <= ST_ACK;
                    end else if (!rx0.empty || !rx1.empty) begin
                        curEngine <= pickEngine;
                        lastData  <= pickEngine;
                        n     <= levelCapped;
                        sum   <= TYPE_RX + (pickEngine ? TYPE_ENGINE1 : 8'h00) + {1'b0, levelCapped};
                        idx   <= 0;
                        state <= ST_HDR;
                    end
                ST_ACK:
                    if (accepted) begin
                        if (idx == 5) state <= ST_IDLE;
                        else idx <= idx + 1;
                    end
                ST_HDR:
                    if (accepted) begin
                        if (idx == 3) begin
                            wordsLeft <= n;
                            state     <= ST_LOAD;
                        end else begin
                            idx <= idx + 1;
                        end
                    end
                ST_LOAD: begin                           // rxRdEn pops this word now
                    wordReg <= curEngine ? rx1.rdData : rx0.rdData;
                    idx     <= 0;
                    state   <= ST_WORD;
                end
                ST_WORD:
                    if (accepted) begin
                        sum <= sum + txByte;
                        if (idx == 3) begin
                            wordsLeft <= wordsLeft - 1;
                            state     <= (wordsLeft == 1) ? ST_SUM : ST_LOAD;
                        end else begin
                            idx <= idx + 1;
                        end
                    end
                ST_SUM:
                    if (accepted) state <= ST_IDLE;
                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule
