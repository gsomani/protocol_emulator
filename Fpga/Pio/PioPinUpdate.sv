// Next value of one 32-bit pin vector (levels or directions). Three writers in
// priority order, later ones override earlier: OUT/MOV (outBase/outCount),
// SET (setBase/setCount) and side-set (sideBase/sideCount).
`default_nettype none

module PioPinUpdate (
    input  logic [31:0] cur,
    input  logic        outEn,
    input  logic [4:0]  outBase,
    input  logic [5:0]  outCount,
    input  logic [31:0] outData,
    input  logic        setEn,
    input  logic [4:0]  setBase,
    input  logic [2:0]  setCount,
    input  logic [4:0]  setData,
    input  logic        sideEn,
    input  logic [4:0]  sideBase,
    input  logic [2:0]  sideCount,
    input  logic [4:0]  sideData,
    output logic [31:0] next
);
    logic [31:0] afterOut, afterSet;

    PioPinMerge #(.MAXN(32)) outMerge (
        .en(outEn), .orig(cur), .base(outBase), .count(outCount), .data(outData), .merged(afterOut));
    PioPinMerge #(.MAXN(5)) setMerge (
        .en(setEn), .orig(afterOut), .base(setBase), .count({3'd0, setCount}), .data(setData), .merged(afterSet));
    PioPinMerge #(.MAXN(5)) sideMerge (
        .en(sideEn), .orig(afterSet), .base(sideBase), .count({3'd0, sideCount}), .data(sideData), .merged(next));
endmodule
