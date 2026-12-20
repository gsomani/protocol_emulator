// Tiny Tapeout ASIC top level: the two-engine PIO loader (PioLoadCore) behind the TT pin interface.
// The same design as the FPGA board top (PioLoadTop), scaled for the tile area (small FIFOs). The chip clock is 60 MHz: the 10BASE-T PHY
// runs on it, the engines and the rest on half of it (30 MHz, ClockHalf).
//
// Pins:  ui[0]  = uartRx (3 Mbaud 8N1, programs and data come in here)
//        ui[1]  = ETH_RD_P, ui[2] = ETH_RD_N (the PHY's receive pair, through the off-chip line parts)
//        ui[7]  = ETH_ENABLE (high: the PHY drives uo[6:5] and the MII takes engine pins 8 to 19)
//        uo[0]  = uartTx
//        uo[1]  = a program is running     uo[2] = last frame rejected
//        uo[3]  = UART framing error seen  uo[4] = serial activity
//        uo[5]  = ETH_TD_P, uo[6] = ETH_TD_N (the PHY's transmit pair)
//        uio[7:0] = PIO pins 0..7 (output enable per pin from the engines, open drain through the direction bit)
// An engine loaded with joinRx (FJOIN_RX) uses its TX FIFO's 64-word macro as its RX FIFO (EthMacRXFcs on engine 1: one record of
// 64 words per received frame).
// rst_n resets everything, through a two-flop synchroniser (two clocks later, at both ends); the core's reset comes after the divided clock runs.
`default_nettype none

module tt_um_pioEmulator #(
    parameter int CLK_HZ           = 30_000_000,   // the core's clock: half the chip clock
    parameter int BAUD             = 3_000_000,    // 10 core clocks a bit (30 MHz), exact; the Dock's FT2232H makes it from 120 MHz
    parameter int TIMEOUT_CLKS     = 300_000,    // 10 ms
    parameter int FIFO_DEPTH       = 64,
    parameter int MAX_FRAME_WORDS  = 64,
    parameter int LED_STRETCH_BITS = 22,         // 2^22 clocks = 140 ms
    parameter bit PROG_SRAM        = 1'b1,       // the program memories are IHP SRAM macros (RM_IHPSG13_1P_64x16_c2), placed and powered by the flow (src/config.json, librelane_plugin_PioSram.py)
    parameter bit FIFO_SRAM        = 1'b1,       // the two TX FIFOs are dual-port IHP SRAM macros (RM_IHPSG13_2P_64x32_c2), 64 words each
    parameter int RX_FIFO_DEPTH    = 16,         // the two RX FIFOs are flops: with four macros the routing did not fit (Asic/README.md); joinRx gives 64
    parameter bit RX_FIFO_SRAM     = 1'b0
) (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    // reset: the pin may change at any time, and every flip-flop samples reset on the clock (all resets are synchronous), so it is
    // synchronised first: all of them then leave reset on the same clock. It also keeps the pin's input delay off the paths
    // through the logic that synthesis merges reset into (the worst setup path of the gds run of 787d361)
    logic rstSync, rstN;
    always_ff @(posedge clk) begin
        rstSync <= rst_n;
        rstN    <= rstSync;
    end

    // the core's clock (30 MHz) and its reset; the PHY keeps clk and rstN
    logic clkHalf, rstHalfN, bootN;
    ClockHalf clockHalf (.clk(clk), .rstN(rstN), .clkHalf(clkHalf), .rstHalfN(rstHalfN), .bootN(bootN));

    PioPinsIf   pins ();
    logic [7:0] padOeInvert;
    logic       run, byteValid, frameOk, frameError, uartFrameError, uartTx;

    PioLoadCore #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .TIMEOUT_CLKS(TIMEOUT_CLKS),
                  .FIFO_DEPTH(FIFO_DEPTH), .MAX_FRAME_WORDS(MAX_FRAME_WORDS), .PROG_SRAM(PROG_SRAM),
                  .FIFO_SRAM(FIFO_SRAM), .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .RX_FIFO_SRAM(RX_FIFO_SRAM)) core (
        .clk(clkHalf), .rstN(rstHalfN), .uartRx(ui_in[0]), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    // pads: released while no program runs, so a half-loaded configuration cannot drive the bus. In a module of its own (PioAsicPads):
    // the Tiny Tapeout tools read this file's ports with read_verilog -sv, which does not parse interface member access
    logic [31:8] miiIn;
    logic [31:0] pinsOutAll, pinsDirAll;
    logic        plusTD, minusTD;
    PioAsicPads pads (
        .pins(pins), .run(run), .oeInvert(padOeInvert), .uioIn(uio_in), .uioOut(uio_out), .uioOe(uio_oe),
        .upperIn(miiIn), .pinsOutAll(pinsOutAll), .pinsDirAll(pinsDirAll));

    // the 10BASE-T PHY: TD on uo[6:5], RD on ui[2:1], the MII on engine pins 8-20
    PioAsicEthernet ethernet (
        .clk(clk), .rstN(rstN), .clkEngine(clkHalf), .rstEngineN(rstHalfN), .run(run), .pinsOut(pinsOutAll), .pinsDir(pinsDirAll),
        .enable(ui_in[7]), .plusRD(ui_in[1]), .minusRD(ui_in[2]), .pinsIn(miiIn), .plusTD(plusTD), .minusTD(minusTD));

    logic rejected, uartError, activity;
    always_ff @(posedge clkHalf) begin
        if (!rstHalfN) begin
            rejected  <= 1'b0;
            uartError <= 1'b0;
        end else begin
            if (frameOk)         rejected  <= 1'b0;
            else if (frameError) rejected  <= 1'b1;
            if (uartFrameError)  uartError <= 1'b1;
        end
    end
    PulseStretch #(.BITS(LED_STRETCH_BITS)) stretch (
        .clk(clkHalf), .rstN(rstHalfN), .pulse(byteValid || !uartTx), .stretched(activity));

    // the UART output idles high through reset and until the core's own reset has run (ClockHalf holds clkHalf still in reset, so the
    // transmitter's flop is not reset before): no stray start bit at 3 Mbaud
    logic uartTxPin;
    assign uartTxPin = uartTx || !bootN || !rstHalfN;
    assign uo_out = {1'b0, minusTD, plusTD, activity, uartError, rejected, run, uartTxPin};

    wire unused = &{ena, ui_in[6:3], 1'b0};
endmodule
