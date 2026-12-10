// Requests to update one 32-bit pin vector (the output levels or the directions)
// in one cycle, from three writers: OUT/MOV, SET and side-set. PioPinUpdate applies
// them in that order, so a later writer overrides an earlier one on the same pin.
// Each writer has an enable and its data; where the data goes comes from the
// PioPinCfgIf bases and counts (side-set: sideCount, the side-set bits minus the
// enable bit).
`default_nettype none

interface PinWriteIf;
    logic        outEn;
    logic [31:0] outData;
    logic        setEn;
    logic [4:0]  setData;
    logic        sideEn;
    logic [4:0]  sideData;
    logic [2:0]  sideCount;

    modport requester (output outEn, outData, setEn, setData, sideEn, sideData, sideCount);
    modport target    (input  outEn, outData, setEn, setData, sideEn, sideData, sideCount);
endinterface
