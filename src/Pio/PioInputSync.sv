// Two-flop synchroniser for the 32 input pins (as on silicon: 2 clock latency).
`default_nettype none

module PioInputSync (
    input  logic        clk,
    input  logic [31:0] pinsIn,
    output logic [31:0] pinsSync
);
    logic [31:0] stage0;
    always_ff @(posedge clk) begin
        stage0   <= pinsIn;
        pinsSync <= stage0;
    end
endmodule
