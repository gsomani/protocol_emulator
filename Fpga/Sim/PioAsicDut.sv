// The Tiny Tapeout ASIC top level tt_um_pioEmulator with plain ports, its UART output brought out as uartTx (the
// testbench decodes it): the top level of the C++ testbench PioAsicTb.cpp (30 MHz clock).
`default_nettype none

module PioAsicDut #(
    parameter bit PROG_SRAM = 1'b0       // 0: program memories in flops; 1: in SRAM macros, as on the chip (PioAsicSramTb)
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       uartRx,
    input  logic [7:0] uioIn,
    output logic [7:0] uoOut,
    output logic       uartTx,
    output logic [7:0] uioOut,
    output logic [7:0] uioOe,
    output logic       uartFrameError
);
    tt_um_pioEmulator #(.PROG_SRAM(PROG_SRAM)) dut (
        .ui_in({7'b0, uartRx}), .uo_out(uoOut), .uio_in(uioIn), .uio_out(uioOut), .uio_oe(uioOe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n));

    assign uartTx         = uoOut[0];
    assign uartFrameError = uoOut[3];           // the ASIC's own receiver flag (a sticky LED)
endmodule
