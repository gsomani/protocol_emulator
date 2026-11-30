// Four PioFifo instances of different depths (2, 8, 64 and 512: the last two are inferred as block RAM) side by side, with
// plain ports, the top level of the C++ testbench PioFifoTb.cpp. Port n belongs to the instance of depth DEPTH_n.
`default_nettype none

module PioFifoDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic [3:0]  clear,
    input  logic [3:0]  wrEn,
    input  logic [31:0] wrData0, wrData1, wrData2, wrData3,
    input  logic [3:0]  rdEn,
    output logic [3:0]  full,
    output logic [3:0]  empty,
    output logic [31:0] rdData0, rdData1, rdData2, rdData3,
    output logic [9:0]  level0, level1, level2, level3
);
    PioFifo #(.DEPTH(2))   f0 (.clk(clk), .rstN(rstN), .clear(clear[0]), .wrEn(wrEn[0]), .wrData(wrData0), .full(full[0]),
                               .rdEn(rdEn[0]), .rdData(rdData0), .empty(empty[0]), .level(level0));
    PioFifo #(.DEPTH(8))   f1 (.clk(clk), .rstN(rstN), .clear(clear[1]), .wrEn(wrEn[1]), .wrData(wrData1), .full(full[1]),
                               .rdEn(rdEn[1]), .rdData(rdData1), .empty(empty[1]), .level(level1));
    PioFifo #(.DEPTH(64))  f2 (.clk(clk), .rstN(rstN), .clear(clear[2]), .wrEn(wrEn[2]), .wrData(wrData2), .full(full[2]),
                               .rdEn(rdEn[2]), .rdData(rdData2), .empty(empty[2]), .level(level2));
    PioFifo #(.DEPTH(512)) f3 (.clk(clk), .rstN(rstN), .clear(clear[3]), .wrEn(wrEn[3]), .wrData(wrData3), .full(full[3]),
                               .rdEn(rdEn[3]), .rdData(rdData3), .empty(empty[3]), .level(level3));
endmodule
