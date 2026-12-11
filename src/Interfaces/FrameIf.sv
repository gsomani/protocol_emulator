// The pieces of a host frame, as FrameParser hands them out (see FrameParser for
// the frame format and the pulse order): frameStart, payloadValid per payload byte
// with its index, then endOk or endBad with a status code.
`default_nettype none

interface FrameIf;
    logic       frameStart;
    logic [7:0] frameType;              // TYPE_LOAD, TYPE_DATA or TYPE_IRQ, without the engine bit
    logic       engine;                 // which engine the frame is for
    logic [6:0] frameLen;               // words in the frame: 1 to 64
    logic       payloadValid;
    logic [8:0] payloadIdx;             // byte number in the payload: up to 256 bytes (64 words)
    logic [7:0] payloadByte;
    logic       endOk;
    logic       endBad;
    logic [2:0] status;

    modport parser (output frameStart, frameType, engine, frameLen, payloadValid, payloadIdx,
                           payloadByte, endOk, endBad, status);
    modport sink   (input  frameStart, frameType, engine, frameLen, payloadValid, payloadIdx,
                           payloadByte, endOk, endBad, status);
endinterface
