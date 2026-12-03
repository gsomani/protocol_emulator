// The Tiny Tapeout ASIC top level tt_um_pioEmulator with plain ports and a HostUartRxDut monitor on its UART output:
// the top level of the C++ testbench PioAsicTb.cpp (5 MHz clock).
`default_nettype none

module PioAsicDut #(
    parameter bit PROG_SRAM = 1'b0       // the ASIC's program memories in SRAM macros (PioAsicSramTb)
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       uartRx,
    input  logic [7:0] uioIn,
    output logic [7:0] uoOut,
    output logic [7:0] uioOut,
    output logic [7:0] uioOe,
    output logic       respValid,
    output logic [7:0] respData,
    output logic       respErr,
    output logic       uartFrameError
);
    tt_um_pioEmulator #(.PROG_SRAM(PROG_SRAM)) dut (
        .ui_in({7'b0, uartRx}), .uo_out(uoOut), .uio_in(uioIn), .uio_out(uioOut), .uio_oe(uioOe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n));

    assign uartFrameError = uoOut[3];           // the ASIC's own receiver flag (a sticky LED)
    HostUartRxDut #(.CLK_HZ(5_000_000)) monitor (.clk(clk), .rstN(rst_n), .rx(uoOut[0]), .data(respData), .valid(respValid), .frameError(respErr));
endmodule
