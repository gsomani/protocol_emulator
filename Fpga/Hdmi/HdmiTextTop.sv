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
    input  logic       clk,       // 27 MHz
    input  logic       keyRstN,
    input  logic       uartRx,
    output logic       uartTx,
    input  logic       pmodRx,
    output logic       pmodTx,
    output logic [3:0] ledN,
    output logic       hdmiTx0P, hdmiTx0N,
    output logic       hdmiTx1P, hdmiTx1N,
    output logic       hdmiTx2P, hdmiTx2N,
    output logic       hdmiTxcP, hdmiTxcN
);
    // ---------------------------------------------------------------- UART engines
    logic [7:0] rxData;
    logic       rxValid;
    UartEcho uart (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx),
        .pmodRx(pmodRx), .pmodTx(pmodTx), .ledN(ledN), .rxData(rxData), .rxValid(rxValid)
    );

    // ---------------------------------------------------------------- clocks and reset
    logic serialClk, pixelClk, pllLock;
    HdmiClocks clocks (.clk(clk), .serialClk(serialClk), .pixelClk(pixelClk), .locked(pllLock));

    logic [3:0] rstSync = 4'd0;
    always_ff @(posedge pixelClk or negedge pllLock)
        if (!pllLock) rstSync <= 4'd0;
        else          rstSync <= {rstSync[2:0], keyRstN};
    logic rstN;
    assign rstN = rstSync[3];

    // ---------------------------------------------------------------- clock crossing
    // Bytes are at least one UART frame (87 us) apart, so a held byte plus a toggle
    // that is synchronised into the pixel domain is safe.
    logic [7:0] rxHold   = 8'd0;
    logic       rxToggle = 1'b0;
    always_ff @(posedge clk) if (rxValid) begin
        rxHold   <= rxData;
        rxToggle <= ~rxToggle;
    end

    logic toggleSync0 = 1'b0, toggleSync1 = 1'b0, togglePrev = 1'b0;
    always_ff @(posedge pixelClk) begin
        toggleSync0 <= rxToggle;
        toggleSync1 <= toggleSync0;
        togglePrev  <= toggleSync1;
    end
    logic newByte;
    assign newByte = toggleSync1 ^ togglePrev;

    // ---------------------------------------------------------------- video
    logic       de, hSync, vSync;
    logic [7:0] red, green, blue;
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
