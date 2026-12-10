// Handles load frames (type 01) from FrameParser: the 43 configuration bytes
// go to PioConfigRegs, the instruction words to the program memory, and the
// engine's run flag follows the frame. The engine stops when a load frame
// starts and restarts only when its checksum is good, so a bad or truncated
// frame leaves it stopped. Words are written as they arrive, which is safe
// because the engine is stopped.
`default_nettype none

module ProgramLoader (
    input  logic        clk,
    input  logic        rstN,
    FrameIf.sink        frame,           // from FrameParser
    WritePortIf.writer  cfg,             // configuration byte write
    WritePortIf.writer  ram,             // instruction memory write
    // engine control
    output logic        run,
    output logic        loadOk           // pulse: program loaded and started
);
    import HostProtocolPkg::*, PioIsaPkg::PROG_ADDR_BITS;

    logic       isLoad;
    logic [PROG_ADDR_BITS:0] wordByte;  // payload index counted from the first word byte (two bytes a word)
    logic [7:0] lowByte;
    assign isLoad   = (frame.frameType == TYPE_LOAD);
    assign wordByte = (PROG_ADDR_BITS + 1)'(frame.payloadIdx - 9'(HEADER_BYTES));

    always_ff @(posedge clk) begin
        cfg.wrEn <= 1'b0;
        ram.wrEn <= 1'b0;
        loadOk  <= 1'b0;

        if (!rstN) begin
            run <= 1'b0;
        end else begin
            if (frame.frameStart && frame.frameType == TYPE_LOAD) run <= 1'b0;

            if (frame.payloadValid && isLoad) begin
                if (frame.payloadIdx < 9'(HEADER_BYTES)) begin
                    cfg.wrEn <= 1'b1;
                    cfg.addr <= frame.payloadIdx[5:0];
                    cfg.data <= frame.payloadByte;
                end else if (!wordByte[0]) begin
                    lowByte <= frame.payloadByte;
                end else begin
                    ram.wrEn   <= 1'b1;
                    ram.addr <= wordByte[PROG_ADDR_BITS:1];
                    ram.data <= {frame.payloadByte, lowByte};
                end
            end

            if (frame.endOk && isLoad) begin
                run    <= 1'b1;
                loadOk <= 1'b1;
            end
        end
    end
endmodule
