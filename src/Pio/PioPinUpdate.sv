// Next value of one 32-bit pin vector (levels or directions). Three writers in
// priority order, later ones override earlier: OUT/MOV (outBase/outCount),
// SET (setBase/setCount) and side-set (sideBase/sideCount).
`default_nettype none

module PioPinUpdate (
    input  logic [31:0] cur,
    PioPinCfgIf.user    pinCfg,          // bases and counts of OUT, SET and side-set
    PinWriteIf.target   req,             // the three writers' enables and data
    output logic [31:0] next
);
    logic [31:0] afterOut, afterSet;

    PioPinMerge #(.MAXN(32)) outMerge (
        .en(req.outEn), .orig(cur), .base(pinCfg.outBase), .count(pinCfg.outCount), .data(req.outData),
        .merged(afterOut));
    PioPinMerge #(.MAXN(5)) setMerge (
        .en(req.setEn), .orig(afterOut), .base(pinCfg.setBase), .count({3'(0), pinCfg.setCount}), .data(req.setData),
        .merged(afterSet));
    PioPinMerge #(.MAXN(5)) sideMerge (
        .en(req.sideEn), .orig(afterSet), .base(pinCfg.sideBase), .count({3'(0), req.sideCount}), .data(req.sideData),
        .merged(next));
endmodule
