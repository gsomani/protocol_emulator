// The pieces of a host frame, as FrameParser hands them out (see FrameParser for
// the frame format and the pulse order): frameStart, payloadValid per payload byte
// with its index, then endOk or endBad with a status code.
`default_nettype none

interface FrameIf;
    logic       frameStart;
    logic [7:0] frameType;
    logic [5:0] frameLen;
    logic       payloadValid;
    logic [6:0] payloadIdx;
    logic [7:0] payloadByte;
    logic       endOk;
    logic       endBad;
    logic [2:0] status;

    modport parser (output frameStart, frameType, frameLen, payloadValid, payloadIdx,
                           payloadByte, endOk, endBad, status);
    modport sink   (input  frameStart, frameType, frameLen, payloadValid, payloadIdx,
                           payloadByte, endOk, endBad, status);
endinterface
