// Tang Primer 20K Dock top level. Wraps the project design (src/project.v,
// the Tiny Tapeout top) so it can be built for FPGA, plus the PIO program ROM.
//
// Placeholder harness: no PIO engine exists yet, so a slow counter walks the
// ROM and the instruction word is fed into the project inputs. Replace
// `tt_um_example` with the real design once it executes the program itself.
`default_nettype none

module FpgaTop (
    input  wire       clk,      // 27 MHz
    input  wire       keyRstN,  // key2, idle high, low = reset
    output wire [3:0] ledN,     // led2..led5, active low
    output wire       uartTx    // to BL702 USB-UART bridge
);
    wire rstN = keyRstN;

    reg [28:0] divider;
    always @(posedge clk) divider <= rstN ? divider + 1'b1 : 29'd0;
    wire [4:0] romAddr = divider[28:24];

    wire [15:0] romInstr;
    wire [4:0]  wrapTarget, wrapSource;
    PioProgramRom rom (
        .clk(clk), .addr(romAddr), .instr(romInstr),
        .wrapTarget(wrapTarget), .wrapSource(wrapSource)
    );

    wire [7:0] uoOut, uioOut, uioOe;
    tt_um_example project (
        .ui_in(romInstr[7:0]), .uo_out(uoOut),
        .uio_in(romInstr[15:8]), .uio_out(uioOut), .uio_oe(uioOe),
        .ena(1'b1), .clk(clk), .rst_n(rstN)
    );

    assign ledN   = ~uoOut[3:0];
    assign uartTx = 1'b1;  // line idles high until the engine drives it

    wire _unused = &{uoOut[7:4], uioOut, uioOe, wrapTarget, wrapSource, 1'b0};
endmodule
