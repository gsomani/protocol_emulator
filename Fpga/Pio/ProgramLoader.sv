// Handles load frames (type 01) from FrameParser: the 25 configuration bytes
// go to PioConfigRegs, the instruction words to the program memory, and the
// engine's run flag follows the frame. The engine stops when a load frame
// starts and restarts only when its checksum is good, so a bad or truncated
// frame leaves it stopped. Words are written as they arrive, which is safe
// because the engine is stopped.
`default_nettype none

module ProgramLoader (
    input  logic        clk,
    input  logic        rstN,
    // from FrameParser
    input  logic        frameStart,
    input  logic [7:0]  frameType,
    input  logic        payloadValid,
    input  logic [6:0]  payloadIdx,
    input  logic [7:0]  payloadByte,
    input  logic        endOk,
    // configuration byte write
    output logic        cfgWrEn,
    output logic [4:0]  cfgAddr,
    output logic [7:0]  cfgData,
    // instruction memory write
    output logic        ramWrEn,
    output logic [4:0]  ramWrAddr,
    output logic [15:0] ramWrData,
    // engine control
    output logic        run,
    output logic        loadOk           // pulse: program loaded and started
);
    localparam logic [7:0] TYPE_LOAD    = 8'h01;
    localparam int         HEADER_BYTES = 25;

    logic       isLoad;
    logic [6:0] wordByte;               // payload index counted from the first word byte
    logic [7:0] lowByte;
    assign isLoad   = (frameType == TYPE_LOAD);
    assign wordByte = payloadIdx - 7'(HEADER_BYTES);

    always_ff @(posedge clk) begin
        cfgWrEn <= 1'b0;
        ramWrEn <= 1'b0;
        loadOk  <= 1'b0;

        if (!rstN) begin
            run <= 1'b0;
        end else begin
            if (frameStart && frameType == TYPE_LOAD) run <= 1'b0;

            if (payloadValid && isLoad) begin
                if (payloadIdx < 7'(HEADER_BYTES)) begin
                    cfgWrEn <= 1'b1;
                    cfgAddr <= payloadIdx[4:0];
                    cfgData <= payloadByte;
                end else if (!wordByte[0]) begin
                    lowByte <= payloadByte;
                end else begin
                    ramWrEn   <= 1'b1;
                    ramWrAddr <= wordByte[5:1];
                    ramWrData <= {payloadByte, lowByte};
                end
            end

            if (endOk && isLoad) begin
                run    <= 1'b1;
                loadOk <= 1'b1;
            end
        end
    end
endmodule
