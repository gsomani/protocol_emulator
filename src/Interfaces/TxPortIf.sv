// CPU side of an engine's TX FIFO (words the program pulls): push with wrEn, wait
// while `full`; `level` is the number of words queued.
`default_nettype none

interface TxPortIf;
    logic        wrEn;
    logic [31:0] wrData;
    logic        full;
    logic [9:0]  level;

    modport producer (output wrEn, wrData, input  full, level);
    modport fifo     (input  wrEn, wrData, output full, level);
endinterface
