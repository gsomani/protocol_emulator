// Behavioural SPI slave for simulation, 32-bit message, MSB first, CPOL 0.
//   CPHA 0: MISO is valid before the first rising edge and changes on falling
//           edges; MOSI is sampled on rising edges.
//   CPHA 1: MISO changes on rising edges; MOSI is sampled on falling edges.
// txBytes[31:24] is sent first; the received bits land in rxBytes the same way.
// Chip select (active low) restarts the message.
`timescale 1ns/1ps
`default_nettype none

module SpiSlaveModel #(
    parameter CPHA = 0
) (
    input  logic        csN,
    input  logic        sck,
    input  logic        mosi,
    output logic        miso,
    input  logic [31:0] txBytes,
    output logic [31:0] rxBytes
);
    logic [5:0] nRise = 0, nFall = 0;   // edges seen since chip select fell

    always @(posedge sck or posedge csN) begin
        if (csN) nRise <= 0;
        else begin
            if (CPHA == 0) rxBytes[31 - nRise[4:0]] <= mosi;
            nRise <= nRise + 6'd1;
        end
    end

    always @(negedge sck or posedge csN) begin
        if (csN) nFall <= 0;
        else begin
            if (CPHA == 1) rxBytes[31 - nFall[4:0]] <= mosi;
            nFall <= nFall + 6'd1;
        end
    end

    // index of the bit currently on MISO
    logic [5:0] txIdx;
    assign txIdx = (CPHA == 0) ? nFall : (nRise - 6'd1);
    assign miso = (csN || txIdx > 6'd31 || (CPHA == 1 && nRise == 0)) ? 1'b0
                                                                      : txBytes[31 - txIdx[4:0]];
endmodule
