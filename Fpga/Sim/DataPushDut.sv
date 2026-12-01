// FrameParser + ProgramLoader + DataPush with plain ports, the top level of the C++
// testbench (DataPushTb.cpp). The TX FIFO is a stub: only `level` is driven (txLevel),
// the words DataPush writes are brought out.
`default_nettype none

module DataPushDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic        byteValid,
    input  logic [7:0]  byteData,
    input  logic [3:0]  txLevel,
    output logic        run,
    output logic        txWrEn,
    output logic [31:0] txWrData,
    output logic        done,
    output logic [2:0]  doneStatus,
    output logic        endBad,
    output logic [2:0]  status
);
    ByteStreamIf rxBytes ();
    assign rxBytes.data  = byteData;
    assign rxBytes.valid = byteValid;
    FrameIf parsed ();
    logic   loadOk;
    FrameParser #(.TIMEOUT_CLKS(200)) parser (.clk(clk), .rstN(rstN), .bytes(rxBytes), .frame(parsed));
    assign endBad = parsed.endBad;
    assign status = parsed.status;

    WritePortIf #(.ADDR_W(5), .DATA_W(8))  cfgWr ();
    WritePortIf #(.ADDR_W(PioIsaPkg::PROG_ADDR_BITS), .DATA_W(16)) progWr ();
    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frame(parsed), .cfg(cfgWr), .ram(progWr), .run(run), .loadOk(loadOk));

    TxPortIf tx ();
    assign tx.full  = 1'b0;
    assign tx.level = txLevel;
    assign txWrEn   = tx.wrEn;
    assign txWrData = tx.wrData;
    DataPush #(.DEPTH(8)) push (
        .clk(clk), .rstN(rstN), .frame(parsed), .run(run), .tx(tx), .done(done), .status(doneStatus));
endmodule
