// The IHP SRAM macro RM_IHPSG13_2P_64x32_c2 (two ports, 64 words x 32 bits) as a black box (its ports, from the PDK's
// verilog model): the view LibreLane's linter reads for the macro ("vh" in src/config.json's MACROS). The supply pins are
// not in the model.
(* blackbox *)
module RM_IHPSG13_2P_64x32_c2 (
    input         A_CLK,
    input         A_MEN,
    input         A_WEN,
    input         A_REN,
    input  [5:0]  A_ADDR,
    input  [31:0] A_DIN,
    input         A_DLY,
    output [31:0] A_DOUT,
    input         B_CLK,
    input         B_MEN,
    input         B_WEN,
    input         B_REN,
    input  [5:0]  B_ADDR,
    input  [31:0] B_DIN,
    input         B_DLY,
    output [31:0] B_DOUT
);
endmodule
