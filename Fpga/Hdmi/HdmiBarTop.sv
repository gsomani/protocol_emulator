// Tang Primer 20K Dock: 640x480 @ 60 Hz colour bars on the HDMI connector
// (DVI-style, no audio). Stage 1 of the HDMI text display.
//
// LED2 (ledN[0]) lights when the PLL is locked. Key 2 restarts the video timing.
`default_nettype none

module HdmiBarTop (
    input  logic       clk,       // 27 MHz
    input  logic       keyRstN,
    output logic [3:0] ledN,
    output logic       hdmiTx0P, hdmiTx0N,
    output logic       hdmiTx1P, hdmiTx1N,
    output logic       hdmiTx2P, hdmiTx2N,
    output logic       hdmiTxcP, hdmiTxcN
);
    logic serialClk, pixelClk, pllLock;
    HdmiClocks clocks (.clk(clk), .serialClk(serialClk), .pixelClk(pixelClk), .locked(pllLock));

    // Reset released once the PLL is locked and key 2 is not pressed.
    logic [3:0] rstSync = 0;
    always_ff @(posedge pixelClk or negedge pllLock)
        if (!pllLock) rstSync <= 0;
        else          rstSync <= {rstSync[2:0], keyRstN};
    logic rstN;
    assign rstN = rstSync[3];

    logic       de, hSync, vSync;
    /* verilator lint_off UNUSEDSIGNAL */  // colour bars depend on x only
    logic [9:0] x, y;
    /* verilator lint_on UNUSEDSIGNAL */
    VideoTiming timing (.clk(pixelClk), .rstN(rstN), .de(de), .hSync(hSync), .vSync(vSync), .x(x), .y(y));

    // Eight vertical bars of 80 pixels: white yellow cyan green magenta red blue black.
    logic [2:0] bar;
    assign bar = (x < 80)  ? 0 : (x < 160) ? 1 : (x < 240) ? 2 :
                     (x < 320) ? 3 : (x < 400) ? 4 : (x < 480) ? 5 :
                     (x < 560) ? 6 : 7;
    logic [7:0] red;
    assign red = (bar == 0 || bar == 1 || bar == 4 || bar == 5) ? 8'hFF : 8'h00;
    logic [7:0] green;
    assign green = (bar == 0 || bar == 1 || bar == 2 || bar == 3) ? 8'hFF : 8'h00;
    logic [7:0] blue;
    assign blue = (bar == 0 || bar == 2 || bar == 4 || bar == 6) ? 8'hFF : 8'h00;

    HdmiTmdsTx tx (
        .pixelClk(pixelClk), .serialClk(serialClk), .rstN(rstN),
        .red(red), .green(green), .blue(blue), .de(de), .hSync(hSync), .vSync(vSync),
        .hdmiTx0P(hdmiTx0P), .hdmiTx0N(hdmiTx0N), .hdmiTx1P(hdmiTx1P), .hdmiTx1N(hdmiTx1N),
        .hdmiTx2P(hdmiTx2P), .hdmiTx2N(hdmiTx2N), .hdmiTxcP(hdmiTxcP), .hdmiTxcN(hdmiTxcN)
    );

    assign ledN = {3'b111, ~pllLock};
endmodule
