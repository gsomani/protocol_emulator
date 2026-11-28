// Receives host frames from a byte stream and hands out their pieces:
//   A5 5A  type  len  payload  checksum
// type 01 = load program: len = 1..MAX_LOAD_WORDS instruction words, payload =
//           26 configuration bytes + 2 bytes per word;
// type 02 = push data:    len = 1..MAX_DATA_WORDS words, payload = 4 bytes per word.
// The checksum makes the sum of every byte from the type through the checksum
// 0 modulo 256. Payload bytes are passed on as they arrive, before the checksum
// is known; consumers must not act on them until endOk.
//
// Pulses: frameStart (type accepted), payloadValid (one payload byte, with its
// index), then endOk or endBad (with a status code: 1 checksum, 2 type, 3 length,
// 4 timeout). A frame that stalls for TIMEOUT_CLKS clocks is abandoned.
`default_nettype none

module FrameParser #(
    parameter int TIMEOUT_CLKS   = 270_000,   // 10 ms at 27 MHz
    parameter int MAX_LOAD_WORDS = 32,
    parameter int MAX_DATA_WORDS = 8
) (
    input  logic          clk,
    input  logic          rstN,
    ByteStreamIf.sink     bytes,
    FrameIf.parser        frame
);
    assign bytes.ready = 1'b1;     // every byte is accepted

    localparam logic [7:0] MAGIC0       = 8'hA5;
    localparam logic [7:0] MAGIC1       = 8'h5A;
    localparam logic [7:0] TYPE_LOAD    = 8'h01;
    localparam logic [7:0] TYPE_DATA    = 8'h02;
    localparam int         HEADER_BYTES = 26;     // configuration bytes of a load frame

    localparam logic [2:0] STATUS_BAD_CHECKSUM = 1;
    localparam logic [2:0] STATUS_BAD_TYPE     = 2;
    localparam logic [2:0] STATUS_BAD_LENGTH   = 3;
    localparam logic [2:0] STATUS_TIMEOUT      = 4;

    typedef enum logic [2:0] {ST_MAGIC0, ST_MAGIC1, ST_TYPE, ST_LEN, ST_PAYLOAD, ST_SUM} state_t;

    state_t      state;
    logic [6:0]  idx, payloadTotal;
    logic [7:0]  sum, sumNext;
    logic [$clog2(TIMEOUT_CLKS+1)-1:0] idleCnt;
    logic        lenOk;

    assign sumNext = sum + bytes.data;
    assign lenOk   = (bytes.data >= 1) &&
                     (bytes.data <= ((frame.frameType == TYPE_LOAD) ? 8'(MAX_LOAD_WORDS) : 8'(MAX_DATA_WORDS)));

    always_ff @(posedge clk) begin
        frame.frameStart   <= 1'b0;
        frame.payloadValid <= 1'b0;
        frame.endOk        <= 1'b0;
        frame.endBad       <= 1'b0;

        if (!rstN) begin
            state   <= ST_MAGIC0;
            idleCnt <= '0;
        end else if (bytes.valid) begin
            idleCnt <= '0;
            case (state)
                ST_MAGIC0:
                    if (bytes.data == MAGIC0) state <= ST_MAGIC1;
                ST_MAGIC1:
                    if (bytes.data == MAGIC1) begin
                        sum   <= 0;
                        state <= ST_TYPE;
                    end else if (bytes.data != MAGIC0) begin
                        state <= ST_MAGIC0;
                    end
                ST_TYPE:
                    if (bytes.data == TYPE_LOAD || bytes.data == TYPE_DATA) begin
                        frame.frameType  <= bytes.data;
                        frame.frameStart <= 1'b1;
                        sum        <= sumNext;
                        state      <= ST_LEN;
                    end else begin
                        frame.endBad <= 1'b1;
                        frame.status <= STATUS_BAD_TYPE;
                        state  <= ST_MAGIC0;
                    end
                ST_LEN:
                    if (lenOk) begin
                        frame.frameLen     <= bytes.data[5:0];
                        payloadTotal <= (frame.frameType == TYPE_LOAD) ? 7'(HEADER_BYTES) + {bytes.data[5:0], 1'b0}
                                                                 : {bytes.data[4:0], 2'b00};
                        idx   <= 0;
                        sum   <= sumNext;
                        state <= ST_PAYLOAD;
                    end else begin
                        frame.endBad <= 1'b1;
                        frame.status <= STATUS_BAD_LENGTH;
                        state  <= ST_MAGIC0;
                    end
                ST_PAYLOAD: begin
                    frame.payloadValid <= 1'b1;
                    frame.payloadIdx   <= idx;
                    frame.payloadByte  <= bytes.data;
                    sum          <= sumNext;
                    idx          <= idx + 1;
                    if (idx + 1 == payloadTotal) state <= ST_SUM;
                end
                ST_SUM: begin
                    if (sumNext == 0) begin
                        frame.endOk <= 1'b1;
                    end else begin
                        frame.endBad <= 1'b1;
                        frame.status <= STATUS_BAD_CHECKSUM;
                    end
                    state <= ST_MAGIC0;
                end
                default: state <= ST_MAGIC0;
            endcase
        end else if (state != ST_MAGIC0) begin
            if (idleCnt == TIMEOUT_CLKS) begin           // sender went quiet mid-frame
                if (state >= ST_TYPE) begin
                    frame.endBad <= 1'b1;
                    frame.status <= STATUS_TIMEOUT;
                end
                state   <= ST_MAGIC0;
                idleCnt <= '0;
            end else begin
                idleCnt <= idleCnt + 1'b1;
            end
        end
    end
endmodule
