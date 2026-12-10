// UART transmitter for the host link: 8N1, LSB first, fixed baud from the
// parameters (same bit timing as HostUartRx). valid/ready handshake: a byte is
// taken on the clock where valid and ready are both high; ready drops for the
// ten bit times it takes to send it.
`default_nettype none

module HostUartTx #(
    parameter int CLK_HZ = 27_000_000,
    parameter int BAUD   = 115_200
) (
    input  logic        clk,
    input  logic        rstN,
    ByteStreamIf.sink   bytes,
    output logic        tx
);
    localparam int CLKS_PER_BIT = (CLK_HZ + BAUD / 2) / BAUD;
    localparam int CNT_BITS     = $clog2(CLKS_PER_BIT);

    logic [8:0]          shift;       // data bits then the stop bit
    logic [3:0]          periodsLeft; // bit times left, including the current one
    logic [CNT_BITS-1:0] cnt;

    assign bytes.ready = (periodsLeft == 0);

    always_ff @(posedge clk) begin
        if (!rstN) begin
            tx          <= 1'b1;
            periodsLeft <= 0;
            cnt         <= '0;                      // reset so gate-level sim cannot leak X into
            shift       <= '1;                      // periodsLeft/tx through the netlist's muxes
        end else if (bytes.ready) begin
            if (bytes.valid) begin
                tx          <= 1'b0;                 // start bit
                shift       <= {1'b1, bytes.data};
                periodsLeft <= 10;
                cnt         <= CNT_BITS'(CLKS_PER_BIT - 1);
            end
        end else if (cnt == '0) begin
            cnt         <= CNT_BITS'(CLKS_PER_BIT - 1);
            periodsLeft <= periodsLeft - 1;
            if (periodsLeft != 1) begin           // next bit: data LSB first, then stop
                tx    <= shift[0];
                shift <= {1'b1, shift[8:1]};
            end
        end else begin
            cnt <= cnt - 1'b1;
        end
    end
endmodule
