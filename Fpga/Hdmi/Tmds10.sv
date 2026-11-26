`default_nettype none

// 10:1 DDR serialiser, bit 0 first.
module Tmds10 (
    input  logic       pclk,
    input  logic       fclk,
    input  logic       rstN,
    input  logic [9:0] d,
    output logic       q
);
    OSER10 ser (
        .D0(d[0]), .D1(d[1]), .D2(d[2]), .D3(d[3]), .D4(d[4]),
        .D5(d[5]), .D6(d[6]), .D7(d[7]), .D8(d[8]), .D9(d[9]),
        .PCLK(pclk), .FCLK(fclk), .RESET(~rstN), .Q(q)
    );
endmodule
