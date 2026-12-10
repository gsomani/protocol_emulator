// The 32 pin signals between an engine and the pad cells: pinsIn is the (not yet
// synchronised) pad level, pinsOut the output level, pinsDir 1 = drive.
`default_nettype none

interface PioPinsIf;
    logic [31:0] pinsIn;
    logic [31:0] pinsOut;
    logic [31:0] pinsDir;

    modport engine (input  pinsIn, output pinsOut, pinsDir);
    modport pads   (output pinsIn, input  pinsOut, pinsDir);
endinterface
