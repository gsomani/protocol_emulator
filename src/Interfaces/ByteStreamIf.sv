// One byte per transfer with ready/valid handshake: the byte on `data` moves when
// `valid` and `ready` are both high. HostUartRx/HostResponder are sources, FrameParser
// (which accepts every byte) and HostUartTx are sinks.
`default_nettype none

interface ByteStreamIf;
    logic [7:0] data;
    logic       valid;
    logic       ready;

    modport source (output data, valid, input  ready);
    modport sink   (input  data, valid, output ready);
endinterface
