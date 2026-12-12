// Handles data frames (type 02) from FrameParser: each word goes into the engine's TX FIFO as soon as its fourth byte
// arrives, but the FIFO is STAGED (PioFifo): the words wait there out of sight, and only when the checksum is good does
// `commit` hand the whole frame to the engine at once. A frame is refused whole (the waiting words are dropped) when the
// engine is not running (status 5) or a word found the FIFO full (status 6); a frame that fails in the parser (bad
// checksum, length, time-out) drops its words too. A frame can therefore carry a sequence of commands that has to run
// without a break (see the USB host): the engine sees all of it in the same clock. No buffer of the frame is kept here:
// the FIFO's memory is the buffer.
// `done` pulses with the result in `status` (0 = pushed), which becomes the acknowledgement.
`default_nettype none

module DataPush (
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

    logic [23:0] low;                    // bytes 0 to 2 of the word being received (little endian)
    logic        overflow;               // a word of this frame did not fit

    always_ff @(posedge clk) begin
        tx.wrEn   <= 1'b0;
        tx.commit <= 1'b0;
        tx.drop   <= 1'b0;
        done      <= 1'b0;
        if (!rstN) begin
            overflow <= 1'b0;
        end else begin
            if (frame.frameStart) overflow <= 1'b0;
            if (frame.payloadValid && frame.frameType == TYPE_DATA) begin
                case (frame.payloadIdx[1:0])
                    2'd0: low[7:0]   <= frame.payloadByte;
                    2'd1: low[15:8]  <= frame.payloadByte;
                    2'd2: low[23:16] <= frame.payloadByte;
                    default: begin
                        if (tx.full) begin
                            overflow <= 1'b1;
                        end else begin
                            tx.wrEn   <= 1'b1;
                            tx.wrData <= {frame.payloadByte, low};
                        end
                    end
                endcase
            end
            if (frame.endOk && frame.frameType == TYPE_DATA) begin
                done <= 1'b1;
                if (!run) begin
                    status  <= STATUS_NOT_RUNNING;
                    tx.drop <= 1'b1;
                end else if (overflow) begin
                    status  <= STATUS_TX_FULL;
                    tx.drop <= 1'b1;
                end else begin
                    status    <= 0;
                    tx.commit <= 1'b1;
                end
            end
            if (frame.endBad) tx.drop <= 1'b1;
        end
    end
endmodule
