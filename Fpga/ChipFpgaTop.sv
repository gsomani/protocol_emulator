// The chip on the FPGA: tt_um_pioEmulator itself (src/PioAsicTop.sv: the chip's clocking, reset, UART
// at 3 Mbaud, engines, 10BASE-T PHY, frame and FIFO sizes), with the program memories and TX FIFOs as flops instead of the IHP SRAM
// macros (PROG_SRAM = FIFO_SRAM = 0), and the chip's pins on the Tang Primer 20K Dock's:
//
//   chip pin      role                            Dock
//   clk           60 MHz: the 27 MHz oscillator through EthernetPLL (27 * 20 / 9)
//   rst_n         key2 (and the PLL's lock)       key2
//   ui[0] / uo[0] UART RX / TX, 3 Mbaud           the BL702 bridge (T13 / M11)
//   uio[4:0]      PIO pins 0-4                    J5 pins 5-9 (uio[7:5]: not wired)
//   uo[1..4]      running, rejected, UART error, activity    led2..led5
//   uo[5], uo[6]  10BASE-T TD+, TD-               J6 pins 7, 8 (through a series resistor each)
//   ui[1], ui[2]  10BASE-T RD+, RD-               J6 pins 6, 5 (as in PioLoadTop)
//   ui[7]         PHY enable strap                high
//
// What stays different from the chip: the memories (flops here, IHP macros there), the PLL on the clock path, the FPGA's cells and
// timing, the Dock's USB-serial bridge.
`default_nettype none

module ChipFpgaTop (
    input  logic       clk,        // 27 MHz board oscillator
    input  logic       keyRstN,    // key2, idle high, low = reset
    input  logic       uartRx,     // from the BL702 USB-UART bridge
    output logic       uartTx,     // to it
    inout  wire  [4:0] pad,        // PMOD J5 pins 5..9 = chip uio[4:0]
    output logic [3:0] ledN,       // led2..led5, active low
    output logic       plusTD,     // J6 pin 7
    output logic       minusTD,    // J6 pin 8
    input  wire        plusRD,     // J6 pin 6
    input  wire        minusRD     // J6 pin 5
);
    logic clk60, rst60N;
    logic keySync0 = 1'b1, keySync = 1'b1;
    always_ff @(posedge clk60) begin
        keySync0 <= keyRstN;
        keySync  <= keySync0;
    end

    EthernetPLL #(.PHY_MHZ(60)) pll (.clk27(clk), .rstN(1'b1), .clk120(clk60), .rst120N(rst60N));   // the port is named clk120, it carries 60 MHz
    logic rstN;
    assign rstN = rst60N && keySync;

    logic [7:0] uioIn, uioOut, uioOe, uoOut;
    tt_um_pioEmulator #(.PROG_SRAM(1'b0), .FIFO_SRAM(1'b0)) chip (
        .ui_in({1'b1, 4'b0000, minusRD, plusRD, uartRx}), .uo_out(uoOut),
        .uio_in(uioIn), .uio_out(uioOut), .uio_oe(uioOe), .ena(1'b1), .clk(clk60), .rst_n(rstN));

    // the bidirectional pins: driven while the chip says so, else released (the J5 pads, as PioPads does)
    genvar i;
    generate
        for (i = 0; i < 5; i = i + 1) begin : padDrive
            assign pad[i] = uioOe[i] ? uioOut[i] : 1'bz;
        end
    endgenerate
    assign uioIn = {3'b000, pad};

    assign uartTx  = uoOut[0];
    assign ledN    = ~uoOut[4:1];          // running, rejected, UART error, activity
    assign plusTD  = uoOut[5];
    assign minusTD = uoOut[6];

    wire unused = &{uoOut[7], uioOut[7:5], uioOe[7:5], 1'b0};
endmodule
