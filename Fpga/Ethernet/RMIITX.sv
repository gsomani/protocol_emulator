// The transmit side of the RMII to the Dock's RTL8201F at 10 Mb/s: the MAC's nibbles (MII TXD and TX_EN, from a PIO
// engine at 27 MHz) to the PHY's 2-bit TXD and TX_EN, on the PHY's 50 MHz REF_CLK.
//
// At 10 Mb/s a nibble takes 20 REF_CLK cycles: TXD[1:0] = nibble bits 1:0 for 10 cycles, then bits 3:2 for 10 (bit 0
// is the first on the line), with TX_EN high for all 20. The MAC sees the same MII as with our own PHY (EthernetTX):
// TX_CLK (2.5 MHz) rises as a nibble starts going out, and the MAC sets the next nibble and TX_EN in that period. They
// come from another clock domain, through two flops here, and are taken in the period's last cycle, 19 cycles (380 ns)
// after the rise: the MAC has about 340 ns (the engines' input synchroniser, the program, the top level's flop).
// TXD and TX_EN to the PHY come from flops on REF_CLK (the RTL8201F wants 4 ns setup and 2 ns hold at its rising edge).
`default_nettype none

module RMIITX (
    input  logic       clk,                       // REF_CLK, 50 MHz
    input  logic       rstN,
    input  logic       enableTX,                  // MII TX_EN, from the 27 MHz domain
    input  logic [3:0] dataTX,                    // MII TXD
    output logic       clockTX,                   // MII TX_CLK, 2.5 MHz, to the MAC
    output logic       enableRMII,                // TX_EN to the PHY
    output logic [1:0] dataRMII                   // TXD[1:0] to the PHY
);
    localparam int NIBBLE_CLOCKS = 20;
    localparam int DIBIT_CLOCKS  = 10;

    logic [4:0] sync0, sync1;                     // {TX_EN, TXD} through two flops
    always_ff @(posedge clk) begin
        sync0 <= {enableTX, dataTX};
        sync1 <= sync0;
    end

    // count: the cycle of the nibble period (0 = the first, when TX_CLK rises and the nibble starts going out)
    logic [4:0] count;
    logic [1:0] upper;                            // the nibble's second dibit
    always_ff @(posedge clk) begin
        if (!rstN) begin
            count      <= '0;
            clockTX    <= 1'b0;
            enableRMII <= 1'b0;
            dataRMII   <= '0;
            upper      <= '0;
        end else begin
            count   <= count == 5'(NIBBLE_CLOCKS - 1) ? '0 : count + 1'b1;
            // high in cycles 0 to 9 of the next count
            clockTX <= count == 5'(NIBBLE_CLOCKS - 1) || count < 5'(DIBIT_CLOCKS - 1);
            if (count == 5'(NIBBLE_CLOCKS - 1)) begin
                enableRMII <= sync1[4];
                dataRMII   <= sync1[4] ? sync1[1:0] : 2'b00;
                upper      <= sync1[4] ? sync1[3:2] : 2'b00;
            end else if (count == 5'(DIBIT_CLOCKS - 1)) begin
                dataRMII   <= upper;
            end
        end
    end
endmodule
