// Stretches a one-clock pulse into 2^BITS clocks so an LED shows it
// (22 bits at 27 MHz is about 155 ms).
`default_nettype none

module PulseStretch #(
    parameter int BITS = 22
) (
    input  logic clk,
    input  logic rstN,
    input  logic pulse,
    output logic stretched
);
    logic [BITS-1:0] cnt;
    assign stretched = (cnt != '0);

    always_ff @(posedge clk) begin
        if (!rstN)       cnt <= '0;
        else if (pulse)  cnt <= '1;
        else if (cnt != '0) cnt <= cnt - 1'b1;
    end
endmodule
