// HDMI clocks: 27 MHz --rPLL--> 126 MHz serial clock --CLKDIV/5--> 25.2 MHz pixel clock.
`default_nettype none

module HdmiClocks (
    input  logic clk,          // 27 MHz
    output logic serialClk,    // 126 MHz (5x pixel clock, DDR)
    output logic pixelClk,     // 25.2 MHz
    output logic locked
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
