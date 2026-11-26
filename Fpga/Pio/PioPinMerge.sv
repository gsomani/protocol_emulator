// Writes `count` bits of data into orig at pins base, base+1, ... (wrapping at 32)
// when en is set; otherwise passes orig through.
//
// Done as a rotate and a mask (log-depth, five mux stages) instead of one
// variable-index write per bit, which synthesises to a much larger and slower
// decode: the data and an all-ones field of `count` bits are rotated left by
// `base`, and the rotated mask selects which pins change.
`default_nettype none

module PioPinMerge #(
    parameter int MAXN = 32          // widest field this instance can write
) (
    input  logic            en,
    input  logic [31:0]     orig,
    input  logic [4:0]      base,
    input  logic [5:0]      count,
    input  logic [MAXN-1:0] data,
    output logic [31:0]     merged
);
    function automatic logic [31:0] rotl32(input logic [31:0] v, input logic [4:0] n);
        logic [31:0] t;
        begin
            t = v;
            if (n[0]) t = {t[30:0],  t[31]};
            if (n[1]) t = {t[29:0],  t[31:30]};
            if (n[2]) t = {t[27:0],  t[31:28]};
            if (n[3]) t = {t[23:0],  t[31:24]};
            if (n[4]) t = {t[15:0],  t[31:16]};
            rotl32 = t;
        end
    endfunction

    logic [31:0] fieldMask, rotData, rotMask;
    assign fieldMask = (count >= 6'd32) ? 32'hFFFF_FFFF : ((32'd1 << count) - 32'd1);
    assign rotData   = rotl32(32'(data) & fieldMask, base);
    assign rotMask   = rotl32(fieldMask, base);
    assign merged    = en ? ((orig & ~rotMask) | rotData) : orig;
endmodule
