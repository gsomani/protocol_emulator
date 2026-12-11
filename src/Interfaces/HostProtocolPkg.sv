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
    localparam logic [7:0] TYPE_IRQ     = 8'h03;   // set IRQ flags (shared by the engines)
    localparam logic [7:0] TYPE_ENGINE1 = 8'h10;   // added to a frame type (both ways) for engine 1; engine 0 frames are unchanged
    localparam logic [7:0] TYPE_ACK     = 8'h81;   // acknowledgement
    localparam logic [7:0] TYPE_RX      = 8'h82;   // words from the engine's RX FIFO

    localparam int         HEADER_BYTES = 43;      // configuration bytes of a load frame (26 settings of the engine, then 17 of its CRC unit)

    // configuration byte numbers in a load frame (see PioConfigRegs)
    typedef enum logic [5:0] {
        CFG_WRAP_BOTTOM    = 0,
        CFG_WRAP_TOP       = 1,
        CFG_SIDE_SET       = 2,
        CFG_CLKDIV_INT_LO  = 3,
        CFG_CLKDIV_INT_HI  = 4,
        CFG_CLKDIV_FRAC    = 5,
        CFG_IN_BASE        = 6,
        CFG_OUT_BASE       = 7,
        CFG_OUT_COUNT      = 8,
        CFG_SET_BASE       = 9,
        CFG_SET_COUNT      = 10,
        CFG_SIDE_BASE      = 11,
        CFG_JMP_PIN        = 12,
        CFG_SHIFT_FLAGS    = 13,
        CFG_PUSH_THRESH    = 14,
        CFG_PULL_THRESH    = 15,
        CFG_PINS_OUT_INIT0 = 16,    // little endian, bytes 0..3
        CFG_PINS_OUT_INIT1 = 17,
        CFG_PINS_OUT_INIT2 = 18,
        CFG_PINS_OUT_INIT3 = 19,
        CFG_PINS_DIR_INIT0 = 20,
        CFG_PINS_DIR_INIT1 = 21,
        CFG_PINS_DIR_INIT2 = 22,
        CFG_PINS_DIR_INIT3 = 23,
        CFG_STATUS         = 24,
        CFG_PAD_OE_INVERT  = 25,
        CFG_CRC_CTL        = 26,    // [5] reflected, [6] feedIn, [7] feedOut (the four numbers below are in the engine's CRC domain, see PioCrc)
        CFG_CRC_POLY0      = 27,    // little endian, bytes 0..3
        CFG_CRC_POLY1      = 28,
        CFG_CRC_POLY2      = 29,
        CFG_CRC_POLY3      = 30,
        CFG_CRC_INIT0      = 31,
        CFG_CRC_INIT1      = 32,
        CFG_CRC_INIT2      = 33,
        CFG_CRC_INIT3      = 34,
        CFG_CRC_XOROUT0    = 35,
        CFG_CRC_XOROUT1    = 36,
        CFG_CRC_XOROUT2    = 37,
        CFG_CRC_XOROUT3    = 38,
        CFG_CRC_RESIDUE0   = 39,
        CFG_CRC_RESIDUE1   = 40,
        CFG_CRC_RESIDUE2   = 41,
        CFG_CRC_RESIDUE3   = 42
    } cfgReg_t;

    // acknowledgement status codes (0 = ok)
    localparam logic [2:0] STATUS_BAD_CHECKSUM = 1;
    localparam logic [2:0] STATUS_BAD_TYPE     = 2;
    localparam logic [2:0] STATUS_BAD_LENGTH   = 3;
    localparam logic [2:0] STATUS_TIMEOUT      = 4;
    localparam logic [2:0] STATUS_NOT_RUNNING  = 5;
    localparam logic [2:0] STATUS_TX_FULL      = 6;
endpackage
