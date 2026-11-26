// ISA sweep: TestIsaA and TestIsaB run on two engines; the words they push to
// the RX FIFO, the final pin levels/directions and the IRQ flags are checked.
`timescale 1ns/1ps
`default_nettype none

module PioIsaTest (
    input  logic        clk,
    input  logic        rstN,
    output logic        done,
    output logic [31:0] errors
);
    `include "TbCheck.svh"

    genvar g;
    logic [1:0]  isaEn = 2'b00;
    logic [1:0]  isaTxWr = 2'b00;
    logic [31:0] isaTxData [0:1];
    logic [1:0]  isaRxEmpty;
    logic [1:0]  isaRxRd = 2'b00;
    logic [31:0] isaRxData [0:1];
    logic [31:0] isaOut [0:1];
    logic [31:0] isaDir [0:1];
    logic [7:0]  isaIrq [0:1];
    logic [1:0]  isaTxFull;
    generate
        for (g = 0; g < 2; g = g + 1) begin : isaSet
            logic [4:0] addr; logic [15:0] instr;
            logic [4:0] wb, wt; logic [2:0] sc; logic so, sp;
            if (g == 0) begin : romA
                TestIsaARom rom(.addr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp));
            end else begin : romB
                TestIsaBRom rom(.addr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp));
            end
            logic [3:0] txLvl, rxLvl;
            PioEngine #(.SM_ID(0)) eng (
                .clk(clk), .rstN(rstN), .enable(isaEn[g]), .clkDivInt(16'd1), .clkDivFrac(8'd0),
                .instrAddr(addr), .instr(instr), .wrapBottom(wb), .wrapTop(wt),
                .sideSetCount(sc), .sideSetOpt(so), .sideSetPindirs(sp),
                .inBase(5'd0), .outBase(5'd0), .outCount(6'd8), .setBase(5'd0), .setCount(3'd5),
                .sideBase(5'd8), .jmpPin(5'd0),
                .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b0), .autoPull(1'b0),
                .pushThresh(5'd0), .pullThresh(5'd0), .statusSel(1'b0), .statusN(4'd0),
                .pinsIn(32'h0000_00A5), .pinsOutInit(32'd0), .pinsDirInit(32'd0),
                .pinsOut(isaOut[g]), .pinsDir(isaDir[g]),
                .txWrEn(isaTxWr[g]), .txWrData(isaTxData[g]), .txFull(isaTxFull[g]), .txLevel(txLvl),
                .rxRdEn(isaRxRd[g]), .rxRdData(isaRxData[g]), .rxEmpty(isaRxEmpty[g]), .rxLevel(rxLvl),
                .irqFlags(isaIrq[g]), .irqClear(8'd0));
        end
    endgenerate

    // drain each RX FIFO into an array
    logic [31:0] isaWords [0:1][0:15];
    integer isaCount0 = 0, isaCount1 = 0;
    always @(posedge clk) begin
        isaRxRd <= 2'b00;
        if (!isaRxEmpty[0] && !isaRxRd[0]) begin isaWords[0][isaCount0] <= isaRxData[0]; isaCount0 <= isaCount0 + 1; isaRxRd[0] <= 1; end
        if (!isaRxEmpty[1] && !isaRxRd[1]) begin isaWords[1][isaCount1] <= isaRxData[1]; isaCount1 <= isaCount1 + 1; isaRxRd[1] <= 1; end
    end

    integer n;
    logic [31:0] expA [0:6];
    logic [31:0] expB [0:4];
    initial begin
        done = 0;  errors = 0;
        expA[0]=32'h00000015; expA[1]=32'hFFFFFFEA; expA[2]=32'hA8000000; expA[3]=32'h01230000;
        expA[4]=32'hFFFFFFFF; expA[5]=32'hA5000000; expA[6]=32'h00000007;
        expB[0]=32'h0000BEEF; expB[1]=32'h0000DEAD; expB[2]=32'h00123456; expB[3]=32'h00000009;
        expB[4]=32'h00000011;

        wait (rstN === 1'b1);
        // FIFOs are cleared while disabled: enable first, then push; the programs block on `pull`.
        isaEn = 2'b11;
        @(posedge clk); isaTxWr[1] <= 1; isaTxData[1] <= 32'hDEADBEEF;
        @(posedge clk); isaTxData[1] <= 32'h12345678;
        @(posedge clk); isaTxData[1] <= 32'h0000E029;
        @(posedge clk); isaTxWr[1] <= 0;
        @(posedge clk);
        repeat (300) @(posedge clk);

        check("isaA count", isaCount0, 7);
        for (n = 0; n < 7; n = n + 1) check("isaA word", isaWords[0][n], expA[n]);
        check("isaB count", isaCount1, 5);
        for (n = 0; n < 5; n = n + 1) check("isaB word", isaWords[1][n], expB[n]);
        check("isaB pinsOut", isaOut[1], 32'h0000017F);
        check("isaB pinsDir", isaDir[1], 32'h00000003);
        check("isaB irq", {24'd0, isaIrq[1]}, 32'h40);
        done = 1;
    end
endmodule
