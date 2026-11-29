// HostUartTx with plain ports, the top level of the C++ testbench (HostUartTxTb.cpp).
// The ByteStreamIf is made here and its members are brought out. An independent
// HostUartRx (inside HostUartRxDut) decodes the tx line as a monitor.
`default_nettype none

module HostUartTxDut (
    input  logic       clk,
    input  logic       rstN,
    input  logic [7:0] data,
    input  logic       valid,
    output logic       ready,
    output logic       tx,
    output logic [7:0] monData,
    output logic       monValid,
    output logic       monErr
);
    ByteStreamIf bytes ();
    assign bytes.data  = data;
    assign bytes.valid = valid;
    assign ready       = bytes.ready;

    HostUartTx dut (.clk(clk), .rstN(rstN), .bytes(bytes), .tx(tx));

    HostUartRxDut monitor (.clk(clk), .rstN(rstN), .rx(tx), .data(monData), .valid(monValid), .frameError(monErr));
endmodule
