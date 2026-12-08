// HostUartTx with plain ports, the top level of the C++ testbench (HostUartTxTb.cpp).
// The ByteStreamIf is made here and its members are brought out; the testbench decodes tx.
`default_nettype none

module HostUartTxDut (
    input  logic       clk,
    input  logic       rstN,
    input  logic [7:0] data,
    input  logic       valid,
    output logic       ready,
    output logic       tx
);
    ByteStreamIf bytes ();
    assign bytes.data  = data;
    assign bytes.valid = valid;
    assign ready       = bytes.ready;

    HostUartTx dut (.clk(clk), .rstN(rstN), .bytes(bytes), .tx(tx));
endmodule
