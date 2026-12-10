// Pin mapping of OUT / SET / side-set / IN / JMP, the initial pin values and
// directions, and which pads have an inverted output enable (open drain; used by
// PioPads, not by the engine).
`default_nettype none

interface PioPinCfgIf;
    logic [4:0]  inBase;
    logic [4:0]  outBase;
    logic [5:0]  outCount;
    logic [4:0]  setBase;
    logic [2:0]  setCount;
    logic [4:0]  sideBase;
    logic [4:0]  jmpPin;

    logic [31:0] pinsOutInit;
    logic [31:0] pinsDirInit;
    logic [7:0]  padOeInvert;       // pad n drives when its direction bit is 0

    modport regs (output inBase, outBase, outCount, setBase, setCount, sideBase, jmpPin, pinsOutInit, pinsDirInit, padOeInvert);
    modport user (input  inBase, outBase, outCount, setBase, setCount, sideBase, jmpPin, pinsOutInit, pinsDirInit, padOeInvert);
endinterface
