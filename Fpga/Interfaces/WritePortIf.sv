// Write port of a small memory or register file: `data` is written to `addr`
// when `wrEn` is high. Used for the configuration bytes (5-bit address, 8-bit
// data) and the program memory (5-bit address, 16-bit data).
`default_nettype none

interface WritePortIf #(
    parameter int ADDR_W = 5,
    parameter int DATA_W = 8
);
    logic              wrEn;
    logic [ADDR_W-1:0] addr;
    logic [DATA_W-1:0] data;

    modport writer (output wrEn, addr, data);
    modport target (input  wrEn, addr, data);
endinterface
