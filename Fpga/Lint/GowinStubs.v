// Lint-only stubs for Gowin primitives that yosys's gowin/cells_sim.v does not model.
// Used by `make lint` (Verilator, as a library file); never simulated or synthesised.
module CLKDIV #(parameter DIV_MODE = "2", parameter GSREN = "false") (
    input  HCLKIN,
    input  RESETN,
    input  CALIB,
    output CLKOUT
);
    assign CLKOUT = HCLKIN;
endmodule
