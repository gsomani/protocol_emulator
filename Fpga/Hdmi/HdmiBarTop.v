// Tang Primer 20K Dock: 640x480 @ 60 Hz colour bars on the HDMI connector
// (DVI-style, no audio). Stage 1 of the HDMI text display.
//
// LED2 (ledN[0]) lights when the PLL is locked. Key 2 restarts the video timing.
`default_nettype none

module HdmiBarTop (
    input  wire       clk,       // 27 MHz
    input  wire       keyRstN,
    output wire [3:0] ledN,
    output wire       hdmiTx0P, hdmiTx0N,
    output wire       hdmiTx1P, hdmiTx1N,
    output wire       hdmiTx2P, hdmiTx2N,
    output wire       hdmiTxcP, hdmiTxcN
);
    wire serialClk, pixelClk, pllLock;
    HdmiClocks clocks (.clk(clk), .serialClk(serialClk), .pixelClk(pixelClk), .locked(pllLock));

    // Reset released once the PLL is locked and key 2 is not pressed.
    reg [3:0] rstSync = 4'd0;
    always @(posedge pixelClk or negedge pllLock)
        if (!pllLock) rstSync <= 4'd0;
        else          rstSync <= {rstSync[2:0], keyRstN};
    wire rstN = rstSync[3];

    wire        de, hSync, vSync;
    wire [9:0]  x, y;
    VideoTiming timing (.clk(pixelClk), .rstN(rstN), .de(de), .hSync(hSync), .vSync(vSync), .x(x), .y(y));

    // Eight vertical bars of 80 pixels: white yellow cyan green magenta red blue black.
    wire [2:0] bar = (x < 10'd80)  ? 3'd0 : (x < 10'd160) ? 3'd1 : (x < 10'd240) ? 3'd2 :
                     (x < 10'd320) ? 3'd3 : (x < 10'd400) ? 3'd4 : (x < 10'd480) ? 3'd5 :
                     (x < 10'd560) ? 3'd6 : 3'd7;
    wire [7:0] red   = (bar == 3'd0 || bar == 3'd1 || bar == 3'd4 || bar == 3'd5) ? 8'hFF : 8'h00;
    wire [7:0] green = (bar == 3'd0 || bar == 3'd1 || bar == 3'd2 || bar == 3'd3) ? 8'hFF : 8'h00;
    wire [7:0] blue  = (bar == 3'd0 || bar == 3'd2 || bar == 3'd4 || bar == 3'd6) ? 8'hFF : 8'h00;

    HdmiTmdsTx tx (
        .pixelClk(pixelClk), .serialClk(serialClk), .rstN(rstN),
        .red(red), .green(green), .blue(blue), .de(de), .hSync(hSync), .vSync(vSync),
        .hdmiTx0P(hdmiTx0P), .hdmiTx0N(hdmiTx0N), .hdmiTx1P(hdmiTx1P), .hdmiTx1N(hdmiTx1N),
        .hdmiTx2P(hdmiTx2P), .hdmiTx2N(hdmiTx2N), .hdmiTxcP(hdmiTxcP), .hdmiTxcN(hdmiTxcN)
    );

    assign ledN = {3'b111, ~pllLock};
endmodule
