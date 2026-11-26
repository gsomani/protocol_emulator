// Writes `count` bits of data into orig at pins base, base+1, ... (wrapping at 32)
// when en is set; otherwise passes orig through.
`default_nettype none

module PioPinMerge #(
    parameter MAXN = 32          // widest field this instance can write
) (
    input  logic            en,
    input  logic [31:0]     orig,
    input  logic [4:0]      base,
    input  logic [5:0]      count,
    input  logic [MAXN-1:0] data,
    output logic [31:0]     merged
);
    integer i;
    always_comb begin
        merged = orig;
        if (en)
            for (i = 0; i < MAXN; i = i + 1)
                if (i < count) merged[base + i[4:0]] = data[i];
    end
endmodule
