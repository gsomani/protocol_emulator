// HostUartRx with plain ports, the top level of the C++ testbench (HostUartRxTb.cpp).
// A module with an interface port cannot be the top level of a Verilator model, so the
// ByteStreamIf is made here and its members are brought out.
`default_nettype none

module HostUartRxDut #(
    parameter int CLK_HZ = 27_000_000       // the clock of the design that is monitored
) (
    input  logic       clk,
    input  logic       rstN,
    input  logic       rx,
    output logic [7:0] data,
    output logic       valid,
    output logic       frameError
);
    ByteStreamIf bytes ();
    assign bytes.ready = 1'b1;     // not used by the receiver
    assign data        = bytes.data;
    assign valid       = bytes.valid;

    HostUartRx #(.CLK_HZ(CLK_HZ)) dut (.clk(clk), .rstN(rstN), .rx(rx), .bytes(bytes), .frameError(frameError));
endmodule
