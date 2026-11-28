// Sends frames back to the host through HostUartTx:
//   acknowledgement  A5 5A 81 01 status checksum        (one per host frame)
//   RX data          A5 5A 82 n  <n x 4 bytes, LE>  checksum
// The checksum makes the sum of every byte from the type through the checksum 0
// modulo 256. Status 0 = ok, 1..6 as FrameParser and DataPush report them.
//
// An acknowledgement goes out before any data. Data frames carry the words that
// are in the engine's RX FIFO when the frame starts (at most MAX_WORDS) and pop
// them as they are sent. One acknowledgement can wait while another is being
// sent; a host that waits for each acknowledgement before sending the next
// frame never loses one.
`default_nettype none

module HostResponder #(
    parameter int MAX_WORDS = 8
) (
    input  logic        clk,
    input  logic        rstN,
    // acknowledgement request
    input  logic        ackValid,
    input  logic [2:0]  ackStatus,
    RxPortIf.consumer   rx,              // engine RX FIFO
    ByteStreamIf.source out              // to HostUartTx
);
    logic [7:0] txByte;
    logic       txValid, txReady;
    assign out.data  = txByte;
    assign out.valid = txValid;
    assign txReady   = out.ready;
    localparam logic [7:0] MAGIC0   = 8'hA5;
    localparam logic [7:0] MAGIC1   = 8'h5A;
    localparam logic [7:0] TYPE_ACK = 8'h81;
    localparam logic [7:0] TYPE_RX  = 8'h82;

    typedef enum logic [2:0] {ST_IDLE, ST_ACK, ST_HDR, ST_LOAD, ST_WORD, ST_SUM} state_t;

    state_t      state;
    logic        ackPending;
    logic [2:0]  pendingStatus, curStatus;
    logic [2:0]  idx;                   // byte index within the current part
    logic [3:0]  wordsLeft, n;
    logic [31:0] wordReg;
    logic [7:0]  sum;
    logic [3:0]  levelCapped;
    logic        accepted;

    assign levelCapped = (rx.level > 4'(MAX_WORDS)) ? 4'(MAX_WORDS) : rx.level;
    assign accepted    = txValid && txReady;
    assign rx.rdEn      = (state == ST_LOAD);

    // byte on offer in each state
    always_comb begin
        txValid = 1'b1;
        txByte  = 8'h00;
        case (state)
            ST_ACK:
                case (idx)
                    0:    txByte = MAGIC0;
                    1:    txByte = MAGIC1;
                    2:    txByte = TYPE_ACK;
                    3:    txByte = 8'h01;
                    3'd4:    txByte = {5'd0, curStatus};
                    default: txByte = 8'd0 - (TYPE_ACK + 8'h01 + {5'd0, curStatus});
                endcase
            ST_HDR:
                case (idx[1:0])
                    0:    txByte = MAGIC0;
                    1:    txByte = MAGIC1;
                    2:    txByte = TYPE_RX;
                    default: txByte = {4'd0, n};
                endcase
            ST_WORD: txByte = wordReg[8 * idx[1:0] +: 8];
            ST_SUM:  txByte = 8'd0 - sum;
            default: txValid = 1'b0;                 // idle and the one-clock FIFO pop
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rstN) begin
            state      <= ST_IDLE;
            ackPending <= 1'b0;
        end else begin
            if (ackValid) begin
                ackPending    <= 1'b1;
                pendingStatus <= ackStatus;
            end

            case (state)
                ST_IDLE:
                    if (ackPending || ackValid) begin    // an acknowledgement requested now wins over data
                        curStatus  <= ackPending ? pendingStatus : ackStatus;
                        ackPending <= ackPending && ackValid;   // a second request stays pending
                        idx        <= 0;
                        state      <= ST_ACK;
                    end else if (!rx.empty) begin
                        n     <= levelCapped;
                        sum   <= TYPE_RX + {4'd0, levelCapped};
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
                    wordReg <= rx.rdData;
                    idx     <= 0;
                    state   <= ST_WORD;
                end
                ST_WORD:
                    if (accepted) begin
                        sum <= sum + txByte;
                        if (idx == 3) begin
                            wordsLeft <= wordsLeft - 4'd1;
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
