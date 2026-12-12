// FrameParser + ProgramLoader + DataPush with plain ports, the top level of the C++
// testbench (DataPushTb.cpp). The TX FIFO is a stub of a STAGED one of 8 words (PioFifo): its level is driven (txLevel),
// it counts the words waiting for a commit, so `full` is level + waiting = 8, and the words DataPush writes, commit and
// drop are brought out.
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
    output logic        txCommit,
    output logic        txDrop,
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

    WritePortIf #(.ADDR_W(6), .DATA_W(8))  cfgWr ();
    WritePortIf #(.ADDR_W(PioIsaPkg::PROG_ADDR_BITS), .DATA_W(16)) progWr ();
    ProgramLoader loader (
        .clk(clk), .rstN(rstN), .frame(parsed), .cfg(cfgWr), .ram(progWr), .run(run), .loadOk(loadOk));

    TxPortIf tx ();
    logic [3:0] waiting;
    always_ff @(posedge clk)
        if (!rstN || tx.commit || tx.drop) waiting <= '0;
        else if (tx.wrEn)                 waiting <= waiting + 4'd1;
    assign tx.full  = (5'(txLevel) + 5'(waiting) >= 5'd8);
    assign tx.level = 10'(txLevel);
    assign txWrEn   = tx.wrEn;
    assign txWrData = tx.wrData;
    assign txCommit = tx.commit;
    assign txDrop   = tx.drop;
    DataPush push (
        .clk(clk), .rstN(rstN), .frame(parsed), .run(run), .tx(tx), .done(done), .status(doneStatus));
endmodule
