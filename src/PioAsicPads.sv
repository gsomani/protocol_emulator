// The PIO pins on the Tiny Tapeout bidirectional pins uio[7:0]: the engines' PioPinsIf to the uio_out / uio_oe / uio_in ports.
// While no program runs (run low) every pin is released, so a half-loaded configuration cannot drive the bus; oeInvert[n] inverts
// the output enable of pin n (see PioPads, the FPGA's counterpart). Pins 8 and up read as the PHY's MII (upperIn).
//
// A module of its own so that tt_um_pioEmulator (PioAsicTop.sv) has no interface member access: the Tiny Tapeout tools read the
// top level's ports with yosys's read_verilog -sv, which does not parse `pins.pinsDir`.
`default_nettype none

module PioAsicPads (
    PioPinsIf.pads     pins,
    input  wire        run,
    input  wire  [7:0] oeInvert,
    input  wire  [7:0] uioIn,
    output logic [7:0] uioOut,
    output logic [7:0] uioOe,
    input  logic [31:8] upperIn,               // the pins above the pads: the PHY's MII (PioAsicEthernet)
    output logic [31:0] pinsOutAll,            // every pin's output and direction, for the PHY's TXD and TX_EN
    output logic [31:0] pinsDirAll
);
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] pinsDirNow;
    /* verilator lint_on UNUSEDSIGNAL */
    assign pinsDirNow  = pins.pinsDir;
    assign uioOut      = pins.pinsOut[7:0];
    assign uioOe       = {8{run}} & (pinsDirNow[7:0] ^ oeInvert);
    assign pinsOutAll  = pins.pinsOut;
    assign pinsDirAll  = pinsDirNow;
    assign pins.pinsIn = {upperIn, uioIn};
endmodule
