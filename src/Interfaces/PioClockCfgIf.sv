// Clock divider setting: divide = clkDivInt + clkDivFrac / 256.
`default_nettype none

interface PioClockCfgIf;
    logic [15:0] clkDivInt;
    logic [7:0]  clkDivFrac;

    modport regs (output clkDivInt, clkDivFrac);
    modport user (input  clkDivInt, clkDivFrac);
endinterface
