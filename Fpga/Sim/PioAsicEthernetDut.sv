// The Tiny Tapeout ASIC top level tt_um_pioEmulator for PioAsicEthernetTb.cpp: the 10BASE-T PHY on (ui[7] high), the transmit pair
// (uo[5] TD+, uo[6] TD-) looped back into the receive pair (ui[2:1] RD-, RD+), as Formal/EthernetLoop.sby does, and the pads and the
// MII transmit signals between the engines and the PHY brought out for the bench's checks. The chip clock is 60 MHz: the PHY's
// clock, the core runs on half of it.
`default_nettype none

module PioAsicEthernetDut (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       uartRx,
    output logic       uartTx,
    output logic       uartFrameError,
    output logic       plusTD,
    output logic       minusTD,
    output logic       clockTX,             // MII TX_CLK, from the PHY (chip clock domain)
    output logic       enableTX,            // MII TX_EN and TXD, from flops of the core's clock domain
    output logic [3:0] dataTX
);
    wire [7:0] uoOut, uioOut, uioOe;

    tt_um_pioEmulator dut (
        .ui_in({1'b1, 4'b0, minusTD, plusTD, uartRx}), .uo_out(uoOut), .uio_in(8'b0), .uio_out(uioOut), .uio_oe(uioOe),
        .ena(1'b1), .clk(clk), .rst_n(rst_n));

    assign uartTx         = uoOut[0];
    assign uartFrameError = uoOut[3];
    assign plusTD   = uoOut[5];
    assign minusTD  = uoOut[6];
    assign clockTX  = dut.ethernet.clockTX;
    assign enableTX = dut.ethernet.enableTX;
    assign dataTX   = dut.ethernet.dataTX;

    wire unused = &{uioOut, uioOe, uoOut[7], uoOut[4], uoOut[2:1], 1'b0};
endmodule
