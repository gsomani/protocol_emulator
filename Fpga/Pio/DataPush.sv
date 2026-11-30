// Handles data frames (type 02) from FrameParser: the words are held until the
// checksum is good, then pushed into the engine's TX FIFO, one per clock: a whole frame
// (up to MAX_WORDS words) is in the FIFO within MAX_WORDS clocks of its last byte, long
// before the engine has used the first words of it, so a frame can carry a whole
// sequence of commands that has to run without a break (see the USB host).
// A frame is refused whole (nothing pushed) when the engine is not running
// (status 5) or the FIFO cannot take all of it (status 6). `done` pulses with the
// result in `status` (0 = pushed), which becomes the acknowledgement.
`default_nettype none

module DataPush #(
    parameter int DEPTH     = 8,         // TX FIFO depth in words
    parameter int MAX_WORDS = 8          // words in a frame (the parser's MAX_DATA_WORDS)
) (
    input  logic        clk,
    input  logic        rstN,
    FrameIf.sink        frame,           // from FrameParser
    // engine side
    input  logic        run,
    TxPortIf.producer   tx,
    // result
    output logic        done,
    output logic [2:0]  status
);
    import HostProtocolPkg::*;

    localparam int BUF_BITS = $clog2(4*MAX_WORDS);
    logic [7:0] dataBuf [0:4*MAX_WORDS-1];
    logic       pushing;
    logic [6:0] count, idx;
    logic [BUF_BITS-1:0] base;          // index of the first byte of word idx
    assign base = BUF_BITS'({idx, 2'b00});

    always_ff @(posedge clk) begin
        tx.wrEn <= 1'b0;
        done   <= 1'b0;

        if (!rstN) begin
            pushing <= 1'b0;
        end else begin
            if (frame.payloadValid && frame.frameType == TYPE_DATA) dataBuf[BUF_BITS'(frame.payloadIdx)] <= frame.payloadByte;

            if (pushing) begin
                tx.wrEn   <= 1'b1;
                tx.wrData <= {dataBuf[base + BUF_BITS'(3)], dataBuf[base + BUF_BITS'(2)],
                             dataBuf[base + BUF_BITS'(1)], dataBuf[base]};
                idx      <= idx + 1;
                if (idx + 1 == count) begin
                    pushing <= 1'b0;
                    done    <= 1'b1;
                    status  <= 0;
                end
            end else if (frame.endOk && frame.frameType == TYPE_DATA) begin
                count <= frame.frameLen;
                idx   <= 0;
                if (!run) begin
                    done   <= 1'b1;
                    status <= STATUS_NOT_RUNNING;
                end else if (12'(tx.level) + 12'(frame.frameLen) > 12'(DEPTH)) begin
                    done   <= 1'b1;
                    status <= STATUS_TX_FULL;
                end else begin
                    pushing <= 1'b1;
                end
            end
        end
    end
endmodule
