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
// of the PHY alone clock it at 120 MHz themselves. With SIM_CLOCK_120 defined (and --timing) the output is a free-running
// 120 MHz clock instead (half period 4.167 ns), for a testbench of the whole board top level with the PHY at its own speed.
`default_nettype none

module EthernetPLL #(
    parameter int PHY_MHZ = 120      // 120, or 60 (the ASIC's PHY clock, 6 clocks a bit): 27 * 20 / 9 with the VCO still at 960 MHz
) (
    input  logic clk27,          // board oscillator
    input  logic rstN,           // reset of the 27 MHz domain
    output logic clk120,         // the PHY clock, PHY_MHZ (the name stays: Fpga/ChipFpgaTop.sdc and the benches use it)
    output logic rst120N         // low until the PLL has locked and rstN is high, synchronised to clk120
);
    logic lock;
`ifdef SIM_CLOCK_120
    logic clkSim = 1'b0;
    always #(500.0 / PHY_MHZ) clkSim = !clkSim;   // half period: 4.167 ns at 120 MHz, 8.333 ns at 60
    assign clk120 = clkSim;
    assign lock   = 1'b1;
`elsif VERILATOR
    assign clk120 = clk27;
    assign lock   = 1'b1;
    wire unused = (PHY_MHZ == 0);                 // no PLL here: the parameter is only for the sim clock and the rPLL
`else
    rPLL #(
        .FCLKIN("27.0"),
        .IDIV_SEL(8),            // 27 / 9 = 3 MHz phase detector
        .FBDIV_SEL(PHY_MHZ == 60 ? 19 : 39),   // 3 * 40 = 120 MHz out (60 MHz: 3 * 20)
        .ODIV_SEL(PHY_MHZ == 60 ? 16 : 8),     // 120 * 8 = 60 * 16 = 960 MHz VCO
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
