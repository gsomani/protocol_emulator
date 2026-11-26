// Tang Primer 20K Dock: UART text on an HDMI screen.
//
//   USB-UART (or PMOD J5) --> UartEcho (PIO UART RX/TX engines, 27 MHz, echoes bytes back)
//                                 |  rxData/rxValid
//                                 +--> toggle/hold clock crossing --> TextDisplay (25.2 MHz)
//                                                                       --> HdmiTmdsTx --> HDMI
//
// Open the board's USB-UART port at 115200 8N1; typed characters echo to the
// terminal and appear on the screen. Key 2 restarts the PIO engines (UartEcho) and
// the video side (the screen is cleared and the banner is redrawn).
`default_nettype none

module HdmiTextTop (
    input  wire       clk,       // 27 MHz
    input  wire       keyRstN,
    input  wire       uartRx,
    output wire       uartTx,
    input  wire       pmodRx,
    output wire       pmodTx,
    output wire [3:0] ledN,
    output wire       hdmiTx0P, hdmiTx0N,
    output wire       hdmiTx1P, hdmiTx1N,
    output wire       hdmiTx2P, hdmiTx2N,
    output wire       hdmiTxcP, hdmiTxcN
);
    // ---------------------------------------------------------------- UART engines
    wire [7:0] rxData;
    wire       rxValid;
    UartEcho uart (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx),
        .pmodRx(pmodRx), .pmodTx(pmodTx), .ledN(ledN), .rxData(rxData), .rxValid(rxValid)
    );

    // ---------------------------------------------------------------- clocks and reset
    wire serialClk, pixelClk, pllLock;
    HdmiClocks clocks (.clk(clk), .serialClk(serialClk), .pixelClk(pixelClk), .locked(pllLock));

    reg [3:0] rstSync = 4'd0;
    always @(posedge pixelClk or negedge pllLock)
        if (!pllLock) rstSync <= 4'd0;
        else          rstSync <= {rstSync[2:0], keyRstN};
    wire rstN = rstSync[3];

    // ---------------------------------------------------------------- clock crossing
    // Bytes are at least one UART frame (87 us) apart, so a held byte plus a toggle
    // that is synchronised into the pixel domain is safe.
    reg [7:0] rxHold   = 8'd0;
    reg       rxToggle = 1'b0;
    always @(posedge clk) if (rxValid) begin
        rxHold   <= rxData;
        rxToggle <= ~rxToggle;
    end

    reg toggleSync0 = 1'b0, toggleSync1 = 1'b0, togglePrev = 1'b0;
    always @(posedge pixelClk) begin
        toggleSync0 <= rxToggle;
        toggleSync1 <= toggleSync0;
        togglePrev  <= toggleSync1;
    end
    wire newByte = toggleSync1 ^ togglePrev;

    // ---------------------------------------------------------------- video
    wire        de, hSync, vSync;
    wire [7:0]  red, green, blue;
    TextDisplay display (
        .clk(pixelClk), .rstN(rstN), .newByte(newByte), .byteIn(rxHold),
        .de(de), .hSync(hSync), .vSync(vSync), .red(red), .green(green), .blue(blue)
    );

    HdmiTmdsTx tx (
        .pixelClk(pixelClk), .serialClk(serialClk), .rstN(rstN),
        .red(red), .green(green), .blue(blue), .de(de), .hSync(hSync), .vSync(vSync),
        .hdmiTx0P(hdmiTx0P), .hdmiTx0N(hdmiTx0N), .hdmiTx1P(hdmiTx1P), .hdmiTx1N(hdmiTx1N),
        .hdmiTx2P(hdmiTx2P), .hdmiTx2N(hdmiTx2N), .hdmiTxcP(hdmiTxcP), .hdmiTxcN(hdmiTxcN)
    );
endmodule
