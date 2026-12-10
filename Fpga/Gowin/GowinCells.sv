// Declarations of the Gowin primitives the FPGA design instantiates, for the yosys-slang frontend. It needs a
// definition of every module in the hierarchy (it dropped --ignore-unknown-modules), and a cell that takes
// parameters must be declared in SystemVerilog: a library loaded into yosys first (read_verilog -lib) loses them.
// (* blackbox *) keeps the instance a cell, which synth_gowin then maps. Ports and parameters as in yosys's
// share/gowin/cells_sim.v. Synthesis only: in simulation the modules that use these take their VERILATOR branch.
`default_nettype none

(* blackbox *)
module rPLL #(
    parameter string FCLKIN         = "100.0",
    parameter string DYN_IDIV_SEL   = "false",
    parameter int    IDIV_SEL       = 0,
    parameter string DYN_FBDIV_SEL  = "false",
    parameter int    FBDIV_SEL      = 0,
    parameter string DYN_ODIV_SEL   = "false",
    parameter int    ODIV_SEL       = 8,
    parameter string PSDA_SEL       = "0000",
    parameter string DYN_DA_EN      = "false",
    parameter string DUTYDA_SEL     = "1000",
    parameter bit    CLKOUT_FT_DIR  = 1'b1,
    parameter bit    CLKOUTP_FT_DIR = 1'b1,
    parameter int    CLKOUT_DLY_STEP  = 0,
    parameter int    CLKOUTP_DLY_STEP = 0,
    parameter string CLKFB_SEL      = "internal",
    parameter string CLKOUT_BYPASS  = "false",
    parameter string CLKOUTP_BYPASS = "false",
    parameter string CLKOUTD_BYPASS = "false",
    parameter int    DYN_SDIV_SEL   = 2,
    parameter string CLKOUTD_SRC    = "CLKOUT",
    parameter string CLKOUTD3_SRC   = "CLKOUT",
    parameter string DEVICE         = "GW1N-1"
) (
    input  wire       CLKIN,
    input  wire       CLKFB,
    input  wire       RESET,
    input  wire       RESET_P,
    input  wire [5:0] FBDSEL,
    input  wire [5:0] IDSEL,
    input  wire [5:0] ODSEL,
    input  wire [3:0] PSDA,
    input  wire [3:0] FDLY,
    input  wire [3:0] DUTYDA,
    output wire       CLKOUT,
    output wire       LOCK,
    output wire       CLKOUTP,
    output wire       CLKOUTD,
    output wire       CLKOUTD3
);
endmodule

(* blackbox *)
module ELVDS_IBUF (
    input  wire I,                                // positive pad (the A pin of an IO pair)
    input  wire IB,                               // negative pad (its B pin)
    output wire O
);
endmodule
