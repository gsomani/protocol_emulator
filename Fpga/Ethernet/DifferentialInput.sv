// A differential input pair into one bit: the GW2A's differential input buffer, a comparator of the two pads with no
// amplitude threshold. ELVDS_IBUF, not TLVDS_IBUF: the pins on PMOD J6 are on the left edge of the chip, where the
// toolchain (apicula) allows only the emulated-LVDS pair type. The positive pad must be the A pin of an IO pair and the
// negative its B pin, each with its own IO_LOC (Fpga/PioLoadTop.cst); nextpnr folds the buffer into the positive
// pad's IBUF. The signal's common mode has to stay inside the buffer's input range (bias the receive centre tap at
// about 1.2 V).
//
// There is no ELVDS_IBUF model in simulation (Verilator), so there the output is the positive pad.
`default_nettype none

module DifferentialInput (
    input  wire  plus,                            // pad A
    /* verilator lint_off UNUSEDSIGNAL */          // the simulation reads only the positive pad
    input  wire  minus,                           // pad B
    /* verilator lint_on UNUSEDSIGNAL */
    output logic level                            // 1 = plus above minus
);
`ifdef VERILATOR
    assign level = plus;
`else
    ELVDS_IBUF buffer (.I(plus), .IB(minus), .O(level));
`endif
endmodule
