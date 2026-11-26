// Shifts bitCnt bits of srcVal into the ISR (IN instruction, before autopush).
`default_nettype none

module PioShiftIn (
    input  logic [31:0] srcVal,
    input  logic [31:0] isr,
    input  logic [5:0]  isrCount,
    input  logic [5:0]  bitCnt,      // 1..32
    input  logic        shiftRight,
    output logic [31:0] nIsr,
    output logic [5:0]  nIsrCount    // saturates at 32
);
    logic [31:0] mask;
    assign mask = (bitCnt >= 6'd32) ? 32'hFFFF_FFFF : ((32'd1 << bitCnt) - 32'd1);
    logic [31:0] data;
    assign data = srcVal & mask;
    logic [5:0] sum;
    assign sum = isrCount + bitCnt;

    assign nIsr = (bitCnt == 6'd32) ? data :
                  shiftRight ? ((isr >> bitCnt) | (data << (6'd32 - bitCnt)))
                             : ((isr << bitCnt) | data);
    assign nIsrCount = (sum > 6'd32) ? 6'd32 : sum;
endmodule
