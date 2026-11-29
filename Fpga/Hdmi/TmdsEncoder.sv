// DVI/HDMI TMDS 8b/10b encoder (one channel), one clock of latency.
// de = 1: encode data (transition-minimised, DC-balanced).
// de = 0: send one of the four control symbols selected by ctrl.
`default_nettype none

module TmdsEncoder (
    input  logic       clk,      // pixel clock
    input  logic       rstN,
    input  logic [7:0] data,
    input  logic [1:0] ctrl,
    input  logic       de,
    output logic [9:0] q         // bit 0 is sent first
);
    // number of set bits in a byte
    function automatic logic [3:0] popCount(input logic [7:0] v);
        popCount = 4'd0;
        for (int i = 0; i < 8; i++) popCount = popCount + 4'(v[i]);
    endfunction

    // Stage 1: transition minimisation to 9 bits.
    logic [3:0] ones;
    assign ones = popCount(data);
    logic useXnor;
    assign useXnor = (ones > 4) || (ones == 4 && !data[0]);

    logic [8:0] qm;
    assign qm[0] = data[0];
    assign qm[1] = useXnor ? ~(qm[0] ^ data[1]) : (qm[0] ^ data[1]);
    assign qm[2] = useXnor ? ~(qm[1] ^ data[2]) : (qm[1] ^ data[2]);
    assign qm[3] = useXnor ? ~(qm[2] ^ data[3]) : (qm[2] ^ data[3]);
    assign qm[4] = useXnor ? ~(qm[3] ^ data[4]) : (qm[3] ^ data[4]);
    assign qm[5] = useXnor ? ~(qm[4] ^ data[5]) : (qm[4] ^ data[5]);
    assign qm[6] = useXnor ? ~(qm[5] ^ data[6]) : (qm[5] ^ data[6]);
    assign qm[7] = useXnor ? ~(qm[6] ^ data[7]) : (qm[6] ^ data[7]);
    assign qm[8] = ~useXnor;

    // Stage 2: DC balancing with a running disparity counter.
    logic [3:0] qmOnes;
    assign qmOnes = popCount(qm[7:0]);
    logic signed [4:0] diff;
    assign diff = $signed({1'b0, qmOnes}) - 5'sd4;     // ones - zeros = 2*(ones-4)
    logic signed [5:0] balance;
    assign balance = {diff, 1'b0};                      // ones - zeros

    logic signed [5:0] disparity;   // running disparity of the stream so far

    always_ff @(posedge clk) begin
        if (!rstN) begin
            disparity <= 6'sd0;
            q         <= 10'b1101010100;
        end else if (!de) begin
            disparity <= 6'sd0;
            case (ctrl)
                2'b00:   q <= 10'b1101010100;
                2'b01:   q <= 10'b0010101011;
                2'b10:   q <= 10'b0101010100;
                default: q <= 10'b1010101011;
            endcase
        end else if (disparity == 6'sd0 || balance == 6'sd0) begin
            q[9]   <= ~qm[8];
            q[8]   <= qm[8];
            q[7:0] <= qm[8] ? qm[7:0] : ~qm[7:0];
            disparity <= qm[8] ? disparity + balance : disparity - balance;
        end else if ((disparity > 6'sd0 && balance > 6'sd0) || (disparity < 6'sd0 && balance < 6'sd0)) begin
            q[9]   <= 1'b1;
            q[8]   <= qm[8];
            q[7:0] <= ~qm[7:0];
            disparity <= disparity + (qm[8] ? 6'sd2 : 6'sd0) - balance;
        end else begin
            q[9]   <= 1'b0;
            q[8]   <= qm[8];
            q[7:0] <= qm[7:0];
            disparity <= disparity - (qm[8] ? 6'sd0 : 6'sd2) + balance;
        end
    end
endmodule
