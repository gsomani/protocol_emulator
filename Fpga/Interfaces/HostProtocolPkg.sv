// Constants of the host link frame format, shared by the modules that parse and
// build frames (see FrameParser and HostResponder for the formats). The Python
// side has the same values in Tools/PioFrame.py.
`default_nettype none

package HostProtocolPkg;
    localparam logic [7:0] MAGIC0       = 8'hA5;
    localparam logic [7:0] MAGIC1       = 8'h5A;

    // frame types: host to FPGA, then FPGA to host
    localparam logic [7:0] TYPE_LOAD    = 8'h01;   // load program
    localparam logic [7:0] TYPE_DATA    = 8'h02;   // push data
    localparam logic [7:0] TYPE_ACK     = 8'h81;   // acknowledgement
    localparam logic [7:0] TYPE_RX      = 8'h82;   // words from the engine's RX FIFO

    localparam int         HEADER_BYTES = 26;      // configuration bytes of a load frame

    // acknowledgement status codes (0 = ok)
    localparam logic [2:0] STATUS_BAD_CHECKSUM = 1;
    localparam logic [2:0] STATUS_BAD_TYPE     = 2;
    localparam logic [2:0] STATUS_BAD_LENGTH   = 3;
    localparam logic [2:0] STATUS_TIMEOUT      = 4;
    localparam logic [2:0] STATUS_NOT_RUNNING  = 5;
    localparam logic [2:0] STATUS_TX_FULL      = 6;
endpackage
