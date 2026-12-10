// The 120 MHz clock of the 10BASE-T PHY, made from the 27 MHz board oscillator by the GW2A's rPLL, and the reset of
// that clock domain. 120 MHz is 12 clocks per 10 Mb/s bit and 6 per Manchester half-bit, so the transmitter's edges
// fall on whole clocks and the receiver oversamples 12 times.
//
// 27 MHz * (FBDIV_SEL + 1) / (IDIV_SEL + 1) = 27 * 40 / 9 = 120 MHz, phase detector at 3 MHz (the least the rPLL takes)
// and VCO at 120 * ODIV_SEL = 960 MHz (500-1250 MHz). The values are those of apicula's calculator:
//   gowin_pll -d GW2A-LV18PG256C8/I7 -i 27 -o 120
// 80 MHz would need a 1 MHz phase detector (27 * 80 / 27), which the rPLL does not take.
//
// There is no rPLL model in simulation (Verilator), so the output is the input clock and lock is high at once: the testbenches
// clock the PHY at 120 MHz themselves.
`default_nettype none

module EthernetPLL (
    input  logic clk27,          // board oscillator
    input  logic rstN,           // reset of the 27 MHz domain
    output logic clk120,
    output logic rst120N         // low until the PLL has locked and rstN is high, synchronised to clk120
);
    logic lock;
`ifdef VERILATOR
    assign clk120 = clk27;
    assign lock   = 1'b1;
`else
    rPLL #(
        .FCLKIN("27.0"),
        .IDIV_SEL(8),            // 27 / 9 = 3 MHz phase detector
        .FBDIV_SEL(39),          // 3 * 40 = 120 MHz out
        .ODIV_SEL(8),            // 120 * 8 = 960 MHz VCO
        .DEVICE("GW2A-18")
    ) pll (
        .CLKIN(clk27), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0),
        .CLKOUT(clk120), .LOCK(lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3());
`endif

    // rstN comes from the 27 MHz domain and lock from the PLL: both are asynchronous to clk120. Two flops; the
    // reset is released two clocks after both are high and asserted within two clocks of either going low.
    logic [1:0] sync = 2'b00;
    always_ff @(posedge clk120) sync <= {sync[0], rstN && lock};
    assign rst120N = sync[1];
endmodule
