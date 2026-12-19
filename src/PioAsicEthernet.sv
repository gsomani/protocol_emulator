// The 10BASE-T PHY on the chip: TD+/TD- and RD+/RD- on pins, the MII on engine pins 8-20 inside (the FPGA
// build, ChipFpgaTop, is this same chip). A module of its own, with plain vectors, so that tt_um_pioEmulator (PioAsicTop.sv) has no interface member access.
// The PHY runs on the chip clock (60 MHz, 6 clocks a bit, the receiver sampling on both edges: HALF_SAMPLES); the engines on clkEngine,
// half of it (ClockHalf). The MII crosses between the 30 MHz engines and the 60 MHz PHY: TXD and TX_EN leave the engine domain from
// flops, the PHY's outputs come from flops of its own and the engines read them through their input synchronisers.
`default_nettype none

module PioAsicEthernet (
    input  logic        clk,                      // the chip clock: the PHY's
    input  logic        rstN,                     // synchronous to clk
    input  logic        clkEngine,                // half of it: the engines'
    input  logic        rstEngineN,               // synchronous to clkEngine
    input  logic        enable,                   // ui_in[7]: the PHY on; low holds it in reset and the MII reads 0
    input  logic        run,                      // an engine program is running
    input  logic [31:0] pinsOut,                  // the engines' pin outputs and directions (engine 0's MII outputs)
    input  logic [31:0] pinsDir,
    input  wire         plusRD,                   // RD+, RD-: ordinary inputs
    input  wire         minusRD,
    output logic [31:8] pinsIn,                   // the MII as the engines read it
    output logic        plusTD,
    output logic        minusTD
);
    localparam int MII_TXD_PIN      = 8;          // TXD[3:0] on pins 8-11
    localparam int MII_TX_EN_PIN    = 12;
    localparam int MII_TX_CLOCK_PIN = 13;
    localparam int MII_RXD_PIN      = 14;         // RXD[3:0] on pins 14-17
    localparam int MII_RX_DV_PIN    = 18;
    localparam int MII_RX_CLOCK_PIN = 19;
    localparam int MII_CRS_PIN      = 20;

    // while off the PHY is in reset (quiet pads, no toggling) and the engines see 0 on pins 8 and up, as without a PHY: in the
    // gate-level simulation an engine's unloaded program memory reads X, and only constant pins keep that X out of the core.
    // The pin is synchronised into each domain
    logic [1:0] enablePhy, enableMii;
    always_ff @(posedge clk)       enablePhy <= {enablePhy[0], enable};
    always_ff @(posedge clkEngine) enableMii <= {enableMii[0], enable};
    logic phyRstN;
    assign phyRstN = rstN && enablePhy[1];

    // TXD and TX_EN from engine 0's pins: they count only while a program runs and the pin's direction is set
    logic       enableTX;
    logic [3:0] dataTX;
    always_ff @(posedge clkEngine) begin
        if (!rstEngineN || !enableMii[1]) begin
            enableTX <= 1'b0;
            dataTX   <= '0;
        end else begin
            enableTX <= run && pinsDir[MII_TX_EN_PIN] && pinsOut[MII_TX_EN_PIN];
            dataTX   <= pinsOut[MII_TXD_PIN +: 4];
        end
    end

    logic       clockTX, validRX, clockRX, carrierRX;
    logic [3:0] dataRX;
    EthernetTX #(.NLP_PERIOD_CLOCKS(960_000), .NLP_PULSE_CLOCKS(6), .CLOCKS_PER_HALF_BIT(3), .START_OF_IDLE_CLOCKS(18)) ethernetTX (
        .clk(clk), .rstN(phyRstN), .enableTX(enableTX), .dataTX(dataTX), .clockTX(clockTX), .busy(),
        .plusTD(plusTD), .minusTD(minusTD));

    logic lineRX;
    EthernetRX #(.HALF_SAMPLES(1'b1), .CLOCKS_PER_BIT(6), .WINDOW(3), .WINDOW_EARLY(3), .ACQUIRE_ERROR(2), .FRACTION(64),
                 .HIGH_CLOCKS(10), .MIN_PERIOD(20)) ethernetRX (
        .clk(clk), .rstN(phyRstN), .plusRX(plusRD), .minusRX(minusRD), .lineRX(lineRX), .dataRX(dataRX),
        .validRX(validRX), .clockRX(clockRX), .carrier(carrierRX));

    always_comb begin
        pinsIn                        = '0;
        pinsIn[MII_TX_CLOCK_PIN]      = clockTX && enableMii[1];
        pinsIn[MII_RXD_PIN +: 4]      = dataRX & {4{enableMii[1]}};
        pinsIn[MII_RX_DV_PIN]         = validRX && enableMii[1];
        pinsIn[MII_RX_CLOCK_PIN]      = clockRX && enableMii[1];
        pinsIn[MII_CRS_PIN]           = carrierRX && enableMii[1];
    end

    wire unused = &{lineRX, pinsOut[31:21], pinsOut[7:0], pinsDir[31:13], pinsDir[11:0], 1'b0};
endmodule
