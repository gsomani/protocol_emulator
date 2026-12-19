// Tang Primer 20K Dock top level: two PIO engines that are programmed over the
// BL702 USB-serial port (115200 8N1). Nothing protocol-specific is built in:
// load a program and settings with Tools/PioLoad.py, feed it data and read
// results with Tools/PioSpi.py (or any frame sender, see docs/Site/HostLink.md).
//
// Pins: PIO pins 0..4 are PMOD J5 pins 5..9 (3.3 V). With the SPI programs:
// pin 0 = MOSI, pin 1 = SCK, pin 2 = MISO (J5 pins 5, 6, 7). Wire pin 0 to pin 2
// for a loopback test.
// LEDs (lit = on): led2 = a program is running, led3 = last load/frame was
// rejected (until the next good load), led4 = UART framing error seen,
// led5 = serial activity. Key 2 restarts everything.
// 10BASE-T transmitter (EthernetTX, 120 MHz) on PMOD J6 pins 7 and 8: TD+ and TD-, each through a series
// resistor to the magnetics. Its MAC side (MII) is on engine pins above the pads, which only engine 0 drives:
//   pins 8-11 = TXD[3:0], pin 12 = TX_EN (outputs: they count only where the pin direction is set),
//   pin 13 = TX_CLK (input). With no Ethernet program loaded the transmitter sends only link pulses.
// 10BASE-T receiver (EthernetRX, 120 MHz) on PMOD J6 pins 6 (RD+) and 5 (RD-), two ordinary inputs (PairInput). Its
// MII outputs are engine inputs: pins 14-17 = RXD[3:0], pin 18 = RX_DV, pin 19 = RX_CLK (one rise per nibble and one
// more, with RX_DV = 0, at the end of a frame), pin 20 = CRS.
`default_nettype none

`ifndef PHY_CLOCK_MHZ
`define PHY_CLOCK_MHZ 120                    // make phy60Top builds with 60 (-DPHY_CLOCK_MHZ=60): the ASIC's PHY, 6 clocks a bit
`endif

`ifndef UART_BAUD
`define UART_BAUD 115200                     // make fastUartTop builds with 3000000 (-DUART_BAUD=3000000): 9 clocks a bit at 27 MHz
`endif

module PioLoadTop #(
    parameter int LED_STRETCH_BITS = 22,     // activity LED hold time, 2^22 clocks = 155 ms
    parameter int UART_BAUD_RATE   = `UART_BAUD,      // the host link's baud rate (8N1)
    parameter int PHY_MHZ          = `PHY_CLOCK_MHZ   // the PHY's clock: 120 (12 clocks a bit), or 60 (6, the receiver on both edges)
) (
    input  logic       clk,        // 27 MHz
    input  logic       keyRstN,    // key2, idle high, low = reset
    input  logic       uartRx,     // from BL702 USB-UART bridge
    output logic       uartTx,     // to BL702 USB-UART bridge
    inout  wire  [4:0] pad,        // PMOD J5 pins 5..9
    output logic [3:0] ledN,       // led2..led5, active low
    output logic       plusTD,     // PMOD J6 pin 7: 10BASE-T TD+ (through a series resistor)
    output logic       minusTD,    // PMOD J6 pin 8: 10BASE-T TD-
    input  wire        plusRD,     // PMOD J6 pin 6: 10BASE-T RD+
    input  wire        minusRD,    // PMOD J6 pin 5: 10BASE-T RD-
    output logic       probeRX     // PMOD J6 pin 9: the receive pair as one bit (PairInput), a test point
);
    // the engine pins of the MII (above the pads)
    localparam int MII_TXD_PIN       = 8;       // TXD[3:0] on pins 8-11
    localparam int MII_TX_EN_PIN     = 12;
    localparam int MII_TX_CLOCK_PIN  = 13;
    localparam int MII_RXD_PIN       = 14;      // RXD[3:0] on pins 14-17
    localparam int MII_RX_DV_PIN     = 18;
    localparam int MII_RX_CLOCK_PIN  = 19;
    localparam int MII_CRS_PIN       = 20;

    // reset: a few clocks after configuration, and while the key is down
    logic [3:0] porCnt = 0;
    logic       keySync0 = 1'b1, keySync = 1'b1;
    always_ff @(posedge clk) begin
        if (porCnt != 4'hF) porCnt <= porCnt + 1;
        keySync0 <= keyRstN;
        keySync  <= keySync0;
    end
    logic rstN;
    assign rstN = (porCnt == 4'hF) && keySync;

    PioPinsIf    pins ();
    /* verilator lint_off UNUSEDSIGNAL */  // only the 5 pad bits are wired out
    logic [7:0]  padOeInvert;
    /* verilator lint_on UNUSEDSIGNAL */
    logic        run, byteValid, frameOk, frameError, uartFrameError;
    PioLoadCore #(.BAUD(UART_BAUD_RATE)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    logic [31:0] padsIn;
    PioPads #(.N_PADS(5)) pads (
        .pad(pad), .enable(run), .oeInvert(padOeInvert[4:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(padsIn));

    // the engines read the pads and, above them, the PHY's MII outputs
    logic       clockTX, validRX, clockRX, carrierRX;
    logic [3:0] dataRX;
    always_comb begin
        pins.pinsIn                       = padsIn;
        pins.pinsIn[MII_TX_CLOCK_PIN]     = clockTX;
        pins.pinsIn[MII_RXD_PIN +: 4]     = dataRX;
        pins.pinsIn[MII_RX_DV_PIN]        = validRX;
        pins.pinsIn[MII_RX_CLOCK_PIN]     = clockRX;
        pins.pinsIn[MII_CRS_PIN]          = carrierRX;
    end

    // status LEDs
    logic rejected = 1'b0, uartError = 1'b0, activity;
    always_ff @(posedge clk) begin
        if (!rstN) begin
            rejected  <= 1'b0;
            uartError <= 1'b0;
        end else begin
            if (frameOk)         rejected  <= 1'b0;
            else if (frameError) rejected  <= 1'b1;
            if (uartFrameError)  uartError <= 1'b1;
        end
    end
    PulseStretch #(.BITS(LED_STRETCH_BITS)) stretch (
        .clk(clk), .rstN(rstN), .pulse(byteValid || !uartTx), .stretched(activity));

    assign ledN = ~{activity, uartError, rejected, run};

    // MII TXD and TX_EN from engine 0's pins. A pin counts only while the engine runs and its direction is set, so a
    // program of another protocol cannot start a frame. They leave this domain from flops (no glitch for the PHY's
    // synchroniser to catch).
    logic       enableTX;
    logic [3:0] dataTX;
    always_ff @(posedge clk) begin
        if (!rstN) begin
            enableTX <= 1'b0;
            dataTX   <= '0;
        end else begin
            enableTX <= run && pins.pinsDir[MII_TX_EN_PIN] && pins.pinsOut[MII_TX_EN_PIN];
            dataTX   <= pins.pinsOut[MII_TXD_PIN +: 4];
        end
    end

    // the 10BASE-T transmitter and receiver in the 120 MHz domain. Their MII outputs come from flops there, and the
    // engines read them through their input synchronisers.
    logic clk120, rst120N;
    EthernetPLL #(.PHY_MHZ(PHY_MHZ)) pll (.clk27(clk), .rstN(rstN), .clk120(clk120), .rst120N(rst120N));
    // the times in clocks of the PHY: 16 ms between link pulses, a 100 ns pulse, 50 ns half-bits, 300 ns start of idle
    EthernetTX #(.NLP_PERIOD_CLOCKS(16_000 * PHY_MHZ), .NLP_PULSE_CLOCKS(PHY_MHZ / 10), .CLOCKS_PER_HALF_BIT(PHY_MHZ / 20),
                 .START_OF_IDLE_CLOCKS(PHY_MHZ * 3 / 10)) ethernetTX (
        .clk(clk120), .rstN(rst120N), .enableTX(enableTX), .dataTX(dataTX), .clockTX(clockTX), .busy(),
        .plusTD(plusTD), .minusTD(minusTD));

    // the receiver's settings at 60 MHz are those of make phy60Sim (Fpga/Ethernet/TODO.md, the ASIC, step 1)
    localparam bit IS_60 = (PHY_MHZ == 60);
    EthernetRX #(.HALF_SAMPLES(IS_60), .CLOCKS_PER_BIT(PHY_MHZ / 10), .FRACTION(IS_60 ? 64 : 32),
                 .HIGH_CLOCKS(PHY_MHZ / 6), .MIN_PERIOD(PHY_MHZ / 3)) ethernetRX (
        .clk(clk120), .rstN(rst120N), .plusRX(plusRD), .minusRX(minusRD), .lineRX(probeRX), .dataRX(dataRX),
        .validRX(validRX), .clockRX(clockRX), .carrier(carrierRX));
endmodule
