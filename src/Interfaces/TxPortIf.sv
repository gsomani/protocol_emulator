// CPU side of an engine's TX FIFO (words the program pulls): push with wrEn, wait
// while `full`; `level` is the number of words queued. When the FIFO is STAGED (the
// host link's, see PioFifo) the words written wait out of sight until `commit`, and
// `drop` forgets them; otherwise commit and drop do nothing.
`default_nettype none

interface TxPortIf;
    logic        wrEn;
    logic [31:0] wrData;
    logic        full;
    logic [9:0]  level;
    logic        commit;
    logic        drop;

    modport producer (output wrEn, wrData, commit, drop, input  full, level);
    modport fifo     (input  wrEn, wrData, commit, drop, output full, level);
endinterface
