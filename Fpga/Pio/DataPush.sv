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
    // from FrameParser
    input  logic [7:0]  frameType,
    input  logic [5:0]  frameLen,
    input  logic        payloadValid,
    input  logic [6:0]  payloadIdx,
    input  logic [7:0]  payloadByte,
    input  logic        endOk,
    // engine side
    input  logic        run,
    input  logic [3:0]  txLevel,
    output logic        txWrEn,
    output logic [31:0] txWrData,
    // result
    output logic        done,
    output logic [2:0]  status
);
    localparam logic [7:0] TYPE_DATA          = 8'h02;
    localparam logic [2:0] STATUS_NOT_RUNNING = 3'd5;
    localparam logic [2:0] STATUS_TX_FULL     = 3'd6;

    logic [7:0] dataBuf [0:4*DEPTH-1];
    logic       pushing;
    logic [5:0] count, idx;

    always_ff @(posedge clk) begin
        txWrEn <= 1'b0;
        done   <= 1'b0;

        if (!rstN) begin
            pushing <= 1'b0;
        end else begin
            if (payloadValid && frameType == TYPE_DATA) dataBuf[payloadIdx] <= payloadByte;

            if (pushing) begin
                txWrEn   <= 1'b1;
                txWrData <= {dataBuf[idx * 6'd4 + 6'd3], dataBuf[idx * 6'd4 + 6'd2],
                             dataBuf[idx * 6'd4 + 6'd1], dataBuf[idx * 6'd4]};
                idx      <= idx + 6'd1;
                if (idx + 6'd1 == count) begin
                    pushing <= 1'b0;
                    done    <= 1'b1;
                    status  <= 3'd0;
                end
            end else if (endOk && frameType == TYPE_DATA) begin
                count <= frameLen;
                idx   <= 6'd0;
                if (!run) begin
                    done   <= 1'b1;
                    status <= STATUS_NOT_RUNNING;
                end else if ({2'b00, txLevel} + frameLen > 6'(DEPTH)) begin
                    done   <= 1'b1;
                    status <= STATUS_TX_FULL;
                end else begin
                    pushing <= 1'b1;
                end
            end
        end
    end
endmodule
