// HDMI (DVI) transmitter: 3x TmdsEncoder + 4x Tmds10 serialiser + TLVDS output buffers.
`default_nettype none

module HdmiTmdsTx (
    input  logic       pixelClk,
    input  logic       serialClk,
    input  logic       rstN,
    input  logic [7:0] red, green, blue,
    input  logic       de, hSync, vSync,        // hSync/vSync active low
    output logic       hdmiTx0P, hdmiTx0N,      // TMDS channel 0 (blue, hsync/vsync)
    output logic       hdmiTx1P, hdmiTx1N,      // TMDS channel 1 (green)
    output logic       hdmiTx2P, hdmiTx2N,      // TMDS channel 2 (red)
    output logic       hdmiTxcP, hdmiTxcN       // TMDS clock (pixel clock)
);
    logic [9:0] tmds0, tmds1, tmds2;
    TmdsEncoder enc0 (.clk(pixelClk), .rstN(rstN), .data(blue),  .ctrl({vSync, hSync}), .de(de), .q(tmds0));
    TmdsEncoder enc1 (.clk(pixelClk), .rstN(rstN), .data(green), .ctrl(2'b00),          .de(de), .q(tmds1));
    TmdsEncoder enc2 (.clk(pixelClk), .rstN(rstN), .data(red),   .ctrl(2'b00),          .de(de), .q(tmds2));

    // TMDS clock channel: 5 ones then 5 zeros per pixel clock.
    localparam [9:0] CLOCK_PATTERN = 10'b0000011111;

    logic ser0, ser1, ser2, serC;
    Tmds10 s0 (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(tmds0),         .q(ser0));
    Tmds10 s1 (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(tmds1),         .q(ser1));
    Tmds10 s2 (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(tmds2),         .q(ser2));
    Tmds10 sc (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(CLOCK_PATTERN), .q(serC));

    TLVDS_OBUF o0 (.I(ser0), .O(hdmiTx0P), .OB(hdmiTx0N));
    TLVDS_OBUF o1 (.I(ser1), .O(hdmiTx1P), .OB(hdmiTx1N));
    TLVDS_OBUF o2 (.I(ser2), .O(hdmiTx2P), .OB(hdmiTx2N));
    TLVDS_OBUF oc (.I(serC), .O(hdmiTxcP), .OB(hdmiTxcN));
endmodule
