// CPU side of an engine's RX FIFO (words the program pushes): `rdData` always shows
// the oldest word and rdEn pops it, unless `empty`; `level` is the number of words.
`default_nettype none

interface RxPortIf;
    logic        rdEn;
    logic [31:0] rdData;
    logic        empty;
    logic [9:0]  level;

    modport consumer (output rdEn, input  rdData, empty, level);
    modport fifo     (input  rdEn, output rdData, empty, level);
endinterface
