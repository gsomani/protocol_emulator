// UART receiver for the host link: 8N1, LSB first, fixed baud from the
// parameters. Receive-only and plain RTL (no PIO), so it works before any
// program is loaded.
//
// The line is synchronised, a start bit must still be low half a bit later
// (shorter glitches are ignored), then every bit is sampled in its middle.
// bytes.valid pulses for one clock with the byte in bytes.data; frameError pulses instead
// when the stop bit is low, after which the receiver waits for the line to
// return high (so a break condition reports one error, not a stream of bytes).
// The bit time is rounded to whole clocks: 27 MHz / 115200 = 234 (0.16 % off).
`default_nettype none

module HostUartRx #(
    parameter int CLK_HZ = 27_000_000,
    parameter int BAUD   = 115_200
) (
    input  logic        clk,
    input  logic        rstN,
    input  logic        rx,
    ByteStreamIf.source bytes,         // `ready` is not used: the receiver cannot wait
    output logic        frameError
);
    localparam int CLKS_PER_BIT = (CLK_HZ + BAUD / 2) / BAUD;
    localparam int CNT_BITS     = $clog2(CLKS_PER_BIT);

    typedef enum logic [2:0] {ST_IDLE, ST_START, ST_DATA, ST_STOP, ST_WAIT_HIGH} state_t;

    state_t               state;
    logic [CNT_BITS-1:0]  cnt;
    logic [2:0]           bitIdx;
    logic [7:0]           shift;
    logic                 rxSync0, rxSync;

    always_ff @(posedge clk) begin
        bytes.valid      <= 1'b0;
        frameError <= 1'b0;
        rxSync0    <= rx;
        rxSync     <= rxSync0;

        if (!rstN) begin
            state   <= ST_IDLE;
            cnt     <= '0;                  // reset so gate-level sim cannot leak X into the
            bitIdx  <= '0;                  // re-encoded state bits via `cnt == '0`
            rxSync0 <= 1'b1;
            rxSync  <= 1'b1;
        end else begin
            case (state)
                ST_IDLE:
                    if (!rxSync) begin
                        cnt   <= CNT_BITS'(CLKS_PER_BIT / 2 - 1);
                        state <= ST_START;
                    end
                ST_START:                                   // middle of the start bit
                    if (cnt == '0) begin
                        if (!rxSync) begin
                            cnt    <= CNT_BITS'(CLKS_PER_BIT - 1);
                            bitIdx <= 0;
                            state  <= ST_DATA;
                        end else begin
                            state <= ST_IDLE;               // glitch, not a start bit
                        end
                    end else begin
                        cnt <= cnt - 1'b1;
                    end
                ST_DATA:
                    if (cnt == '0) begin
                        shift <= {rxSync, shift[7:1]};
                        cnt   <= CNT_BITS'(CLKS_PER_BIT - 1);
                        if (bitIdx == 7) state <= ST_STOP;
                        bitIdx <= bitIdx + 1;
                    end else begin
                        cnt <= cnt - 1'b1;
                    end
                ST_STOP:
                    if (cnt == '0) begin
                        if (rxSync) begin
                            bytes.data  <= shift;
                            bytes.valid <= 1'b1;
                            state <= ST_IDLE;
                        end else begin
                            frameError <= 1'b1;
                            state      <= ST_WAIT_HIGH;
                        end
                    end else begin
                        cnt <= cnt - 1'b1;
                    end
                ST_WAIT_HIGH:
                    if (rxSync) state <= ST_IDLE;
                default:
                    state <= ST_IDLE;
            endcase
        end
    end
endmodule
