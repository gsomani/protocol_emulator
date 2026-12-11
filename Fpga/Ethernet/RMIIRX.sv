// The receive side of the RMII from the Dock's RTL8201F at 10 Mb/s: the PHY's 2-bit RXD and CRS_DV, on its 50 MHz
// REF_CLK, to the same MII as our own PHY gives the MAC (MIIRXAlign: a nibble at every rise of RX_CLK, the preamble and
// SFD left out, RX_DV = 0 at one more rise for the end).
//
// At 10 Mb/s the PHY holds each dibit for 10 REF_CLK cycles; RXD[0] is the earlier bit on the line. The dibits start on
// a grid the MAC has to find: RXD changes only at its boundaries, so every change of RXD restarts the count of the
// cycle, and the dibit is taken in its 5th cycle (the preamble, 01 01 01 ..., has a change at its start and the SFD's
// last dibit, 11, another). Both inputs go through two flops first (the PHY's output delay is not known).
//
// CRS_DV is the carrier until it goes, and then, while the PHY still has data, it toggles: low in the first dibit of a
// nibble and high in the second. So the carrier here ends at two dibits in a row with CRS_DV low. The first of them is
// passed on (it may be data); when it is not, it is half a nibble, which MIIRXAlign drops at the end of the frame.
`default_nettype none

module RMIIRX #(
    parameter int HIGH_CLOCKS = 8,                // RX_CLK high time (160 ns)
    parameter int MIN_PERIOD  = 17                // REF_CLK cycles between two rises of RX_CLK (a nibble takes 20)
) (
    input  logic       clk,                       // REF_CLK, 50 MHz
    input  logic       rstN,
    input  logic [1:0] dataRMII,                  // RXD[1:0] from the PHY
    input  logic       validRMII,                 // CRS_DV
    output logic [3:0] dataRX,                    // MII RXD, to the MAC
    output logic       validRX,                   // MII RX_DV
    output logic       clockRX,                   // MII RX_CLK
    output logic       carrier                    // MII CRS
);
    localparam int DIBIT_CLOCKS = 10;
    localparam int SAMPLE_CYCLE = 4;              // the cycle of the dibit it is taken in (0 = the first)

    logic [1:0] rxd0, rxd;
    logic       crs0, crs;
    always_ff @(posedge clk) begin
        {rxd0, crs0} <= {dataRMII, validRMII};
        {rxd, crs}   <= {rxd0, crs0};
    end

    // cycle: of the dibit in rxd (0 when rxd has just changed)
    logic [3:0] cycle;
    always_ff @(posedge clk) begin
        if (!rstN)                                cycle <= '0;
        else if (rxd0 != rxd)                     cycle <= '0;
        else if (cycle == 4'(DIBIT_CLOCKS - 1))   cycle <= '0;
        else                                      cycle <= cycle + 1'b1;
    end

    // every dibit taken: the carrier, and two bits for MIIRXAlign in the next two cycles while it is on
    logic       crsLast, nextCarrier;
    logic [1:0] dibit;
    logic [1:0] bitsLeft;
    assign nextCarrier = crs || (crsLast && carrier);
    always_ff @(posedge clk) begin
        if (!rstN) begin
            crsLast  <= 1'b0;
            carrier  <= 1'b0;
            bitsLeft <= '0;
            dibit    <= '0;
        end else if (cycle == 4'(SAMPLE_CYCLE)) begin
            crsLast  <= crs;
            carrier  <= nextCarrier;
            dibit    <= rxd;
            bitsLeft <= nextCarrier ? 2'd2 : 2'd0;
        end else if (bitsLeft != 0) begin
            dibit    <= dibit >> 1;
            bitsLeft <= bitsLeft - 1'b1;
        end
    end

    MIIRXAlign #(.HIGH_CLOCKS(HIGH_CLOCKS), .MIN_PERIOD(MIN_PERIOD)) align (
        .clk(clk), .rstN(rstN), .bitValid(bitsLeft != 0), .bitValue(dibit[0]), .carrier(carrier),
        .dataRX(dataRX), .validRX(validRX), .clockRX(clockRX));
endmodule
