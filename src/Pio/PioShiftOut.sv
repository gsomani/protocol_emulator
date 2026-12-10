// Shifts bitCnt bits out of the OSR (OUT instruction, after any autopull).
`default_nettype none

module PioShiftOut (
    input  logic [31:0] osr,
    input  logic [5:0]  osrCount,
    input  logic [5:0]  bitCnt,      // 1..32
    input  logic        shiftRight,
    output logic [31:0] data,        // the bits shifted out, right-aligned
    output logic [31:0] nOsr,
    output logic [5:0]  nOsrCount    // saturates at 32 (= empty)
);
    logic [31:0] mask;
    assign mask = (bitCnt >= 32) ? 32'hFFFF_FFFF : ((1 << bitCnt) - 1);
    logic [5:0] sum;
    assign sum = osrCount + bitCnt;

    assign data = shiftRight ? (osr & mask)
                             : ((bitCnt == 32) ? osr : (osr >> (32 - bitCnt)));
    assign nOsr = (bitCnt == 32) ? 0 : (shiftRight ? (osr >> bitCnt) : (osr << bitCnt));
    assign nOsrCount = (sum > 32) ? 32 : sum;
endmodule
