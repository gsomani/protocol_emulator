// Handles data frames (type 02) from FrameParser: the words are held until the
// checksum is good, then pushed into the engine's TX FIFO, one per clock.
// A frame is refused whole (nothing pushed) when the engine is not running
// (status 5) or the FIFO cannot take all of it (status 6). `done` pulses with the
// result in `status` (0 = pushed), which becomes the acknowledgement.
`default_nettype none

module DataPush #(
    parameter int DEPTH = 8              // TX FIFO depth in words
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

    localparam int BUF_BITS = $clog2(4*DEPTH);
    logic [7:0] dataBuf [0:4*DEPTH-1];
    logic       pushing;
    logic [5:0] count, idx;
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
                end else if ({2'b00, tx.level} + frame.frameLen > 6'(DEPTH)) begin
                    done   <= 1'b1;
                    status <= STATUS_TX_FULL;
                end else begin
                    pushing <= 1'b1;
                end
            end
        end
    end
endmodule
