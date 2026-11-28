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

    // configuration byte numbers in a load frame (see PioConfigRegs)
    typedef enum logic [4:0] {
        CFG_WRAP_BOTTOM    = 5'd0,
        CFG_WRAP_TOP       = 5'd1,
        CFG_SIDE_SET       = 5'd2,
        CFG_CLKDIV_INT_LO  = 5'd3,
        CFG_CLKDIV_INT_HI  = 5'd4,
        CFG_CLKDIV_FRAC    = 5'd5,
        CFG_IN_BASE        = 5'd6,
        CFG_OUT_BASE       = 5'd7,
        CFG_OUT_COUNT      = 5'd8,
        CFG_SET_BASE       = 5'd9,
        CFG_SET_COUNT      = 5'd10,
        CFG_SIDE_BASE      = 5'd11,
        CFG_JMP_PIN        = 5'd12,
        CFG_SHIFT_FLAGS    = 5'd13,
        CFG_PUSH_THRESH    = 5'd14,
        CFG_PULL_THRESH    = 5'd15,
        CFG_PINS_OUT_INIT0 = 5'd16,    // little endian, bytes 0..3
        CFG_PINS_OUT_INIT1 = 5'd17,
        CFG_PINS_OUT_INIT2 = 5'd18,
        CFG_PINS_OUT_INIT3 = 5'd19,
        CFG_PINS_DIR_INIT0 = 5'd20,
        CFG_PINS_DIR_INIT1 = 5'd21,
        CFG_PINS_DIR_INIT2 = 5'd22,
        CFG_PINS_DIR_INIT3 = 5'd23,
        CFG_STATUS         = 5'd24,
        CFG_PAD_OE_INVERT  = 5'd25
    } cfgReg_t;

    // acknowledgement status codes (0 = ok)
    localparam logic [2:0] STATUS_BAD_CHECKSUM = 1;
    localparam logic [2:0] STATUS_BAD_TYPE     = 2;
    localparam logic [2:0] STATUS_BAD_LENGTH   = 3;
    localparam logic [2:0] STATUS_TIMEOUT      = 4;
    localparam logic [2:0] STATUS_NOT_RUNNING  = 5;
    localparam logic [2:0] STATUS_TX_FULL      = 6;
endpackage
