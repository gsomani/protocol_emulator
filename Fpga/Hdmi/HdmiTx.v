// HDMI (DVI) transmitter pieces shared by the colour-bar and text demos.
//
//   HdmiClocks: 27 MHz --rPLL--> 126 MHz serial clock --CLKDIV/5--> 25.2 MHz pixel clock
//   HdmiTmdsTx: 3x TmdsEncoder + 4x 10:1 serialiser + TLVDS output buffers
`default_nettype none

module HdmiClocks (
    input  wire clk,          // 27 MHz
    output wire serialClk,    // 126 MHz (5x pixel clock, DDR)
    output wire pixelClk,     // 25.2 MHz
    output wire locked
);
    // fout = 27 * (FBDIV+1) / (IDIV+1) = 27 * 14 / 3 = 126 MHz, VCO = 126 * 8 = 1008 MHz
    rPLL #(
        .FCLKIN("27"), .DEVICE("GW2A-18"),
        .IDIV_SEL(2), .FBDIV_SEL(13), .ODIV_SEL(8),
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"), .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT")
    ) pll (
        .CLKIN(clk), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0), .PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0),
        .CLKOUT(serialClk), .LOCK(locked), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3()
    );

    CLKDIV #(.DIV_MODE("5"), .GSREN("false")) clkDiv (
        .HCLKIN(serialClk), .RESETN(locked), .CALIB(1'b0), .CLKOUT(pixelClk)
    );
endmodule

module HdmiTmdsTx (
    input  wire       pixelClk,
    input  wire       serialClk,
    input  wire       rstN,
    input  wire [7:0] red, green, blue,
    input  wire       de, hSync, vSync,        // hSync/vSync active low
    output wire       hdmiTx0P, hdmiTx0N,      // TMDS channel 0 (blue, hsync/vsync)
    output wire       hdmiTx1P, hdmiTx1N,      // TMDS channel 1 (green)
    output wire       hdmiTx2P, hdmiTx2N,      // TMDS channel 2 (red)
    output wire       hdmiTxcP, hdmiTxcN       // TMDS clock (pixel clock)
);
    wire [9:0] tmds0, tmds1, tmds2;
    TmdsEncoder enc0 (.clk(pixelClk), .rstN(rstN), .data(blue),  .ctrl({vSync, hSync}), .de(de), .q(tmds0));
    TmdsEncoder enc1 (.clk(pixelClk), .rstN(rstN), .data(green), .ctrl(2'b00),          .de(de), .q(tmds1));
    TmdsEncoder enc2 (.clk(pixelClk), .rstN(rstN), .data(red),   .ctrl(2'b00),          .de(de), .q(tmds2));

    // TMDS clock channel: 5 ones then 5 zeros per pixel clock.
    localparam [9:0] CLOCK_PATTERN = 10'b0000011111;

    wire ser0, ser1, ser2, serC;
    Tmds10 s0 (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(tmds0),         .q(ser0));
    Tmds10 s1 (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(tmds1),         .q(ser1));
    Tmds10 s2 (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(tmds2),         .q(ser2));
    Tmds10 sc (.pclk(pixelClk), .fclk(serialClk), .rstN(rstN), .d(CLOCK_PATTERN), .q(serC));

    TLVDS_OBUF o0 (.I(ser0), .O(hdmiTx0P), .OB(hdmiTx0N));
    TLVDS_OBUF o1 (.I(ser1), .O(hdmiTx1P), .OB(hdmiTx1N));
    TLVDS_OBUF o2 (.I(ser2), .O(hdmiTx2P), .OB(hdmiTx2N));
    TLVDS_OBUF oc (.I(serC), .O(hdmiTxcP), .OB(hdmiTxcN));
endmodule

// 10:1 DDR serialiser, bit 0 first.
module Tmds10 (
    input  wire       pclk,
    input  wire       fclk,
    input  wire       rstN,
    input  wire [9:0] d,
    output wire       q
);
    OSER10 ser (
        .D0(d[0]), .D1(d[1]), .D2(d[2]), .D3(d[3]), .D4(d[4]),
        .D5(d[5]), .D6(d[6]), .D7(d[7]), .D8(d[8]), .D9(d[9]),
        .PCLK(pclk), .FCLK(fclk), .RESET(~rstN), .Q(q)
    );
endmodule
