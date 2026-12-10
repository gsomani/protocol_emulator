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
// clockProbe (PMOD J6 pins 7 and 8): the 120 MHz clock of the coming 10BASE-T PHY, divided down (EthernetClockProbe).
`default_nettype none

module PioLoadTop #(
    parameter int LED_STRETCH_BITS = 22      // activity LED hold time, 2^22 clocks = 155 ms
) (
    input  logic       clk,        // 27 MHz
    input  logic       keyRstN,    // key2, idle high, low = reset
    input  logic       uartRx,     // from BL702 USB-UART bridge
    output logic       uartTx,     // to BL702 USB-UART bridge
    inout  wire  [4:0] pad,        // PMOD J5 pins 5..9
    output logic [3:0] ledN,       // led2..led5, active low
    output logic [1:0] clockProbe  // PMOD J6 pin 7 = 120 MHz / 2^27 (0.89 Hz), pin 8 = 120 MHz / 16 (7.5 MHz)
);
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
    PioLoadCore core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    PioPads #(.N_PADS(5)) pads (
        .pad(pad), .enable(run), .oeInvert(padOeInvert[4:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(pins.pinsIn));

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

    // the 120 MHz domain of the 10BASE-T PHY; for now only a probe of its clock
    logic clk120, rst120N;
    EthernetPLL pll (.clk27(clk), .rstN(rstN), .clk120(clk120), .rst120N(rst120N));
    EthernetClockProbe probe (.clk120(clk120), .rst120N(rst120N), .slow(clockProbe[0]), .fast(clockProbe[1]));
endmodule
