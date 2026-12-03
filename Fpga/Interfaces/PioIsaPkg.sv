// Named encodings of the PIO instruction fields (RP2040/RP2350), used by the
// decode and execute logic instead of raw binary numbers.
`default_nettype none

package PioIsaPkg;
    // Program memory: 2 ** PROG_ADDR_BITS instruction words per engine. The RP2040/RP2350 have 32 (5 bits, which is also the width of the
    // JMP address field); here the program counter, the wrap points and the memory are PROG_ADDR_BITS wide. Programs of up to 32 words
    // behave exactly as on silicon. A longer program needs relative jumps (PioProgramCfgIf.relativeJumps): the JMP field is then a signed offset.
    // Tools/PioToHex (MAX_PROGRAM_WORDS) and Tools/PioFrame.py (PROG_ADDR_BITS) must have the same value; PioFrameTest.py checks that.
    localparam int PROG_ADDR_BITS = 6;
    localparam int PROG_WORDS     = 1 << PROG_ADDR_BITS;

    // bits 15:13 of every instruction
    typedef enum logic [2:0] {
        OP_JMP       = 3'b000,
        OP_WAIT      = 3'b001,
        OP_IN        = 3'b010,
        OP_OUT       = 3'b011,
        OP_PUSH_PULL = 3'b100,     // bit 7 selects: 0 = PUSH, 1 = PULL
        OP_MOV       = 3'b101,
        OP_IRQ       = 3'b110,
        OP_SET       = 3'b111
    } opcode_t;

    // JMP condition, bits 7:5
    typedef enum logic [2:0] {
        JMP_ALWAYS   = 3'b000,
        JMP_X_ZERO   = 3'b001,     // !x
        JMP_X_DEC    = 3'b010,     // x--  (taken if x was non-zero, then decrement)
        JMP_Y_ZERO   = 3'b011,     // !y
        JMP_Y_DEC    = 3'b100,     // y--
        JMP_X_NE_Y   = 3'b101,     // x!=y
        JMP_PIN      = 3'b110,
        JMP_NOT_OSRE = 3'b111      // !osre
    } jmpCond_t;

    // WAIT source, bits 6:5
    typedef enum logic [1:0] {
        WAIT_GPIO    = 2'b00,
        WAIT_PIN     = 2'b01,
        WAIT_IRQ     = 2'b10,
        WAIT_JMPPIN  = 2'b11
    } waitSrc_t;

    // IN source (bits 7:5) and MOV source (bits 2:0); STATUS is for MOV only. CRC (an extension, not on silicon) is the CRC register XOR crcXorOut.
    typedef enum logic [2:0] {
        SRC_PINS     = 3'b000,
        SRC_X        = 3'b001,
        SRC_Y        = 3'b010,
        SRC_NULL     = 3'b011,
        SRC_CRC      = 3'b100,
        SRC_STATUS   = 3'b101,
        SRC_ISR      = 3'b110,
        SRC_OSR      = 3'b111
    } srcSel_t;

    // OUT destination, bits 7:5
    typedef enum logic [2:0] {
        OUT_PINS     = 3'b000,
        OUT_X        = 3'b001,
        OUT_Y        = 3'b010,
        OUT_NULL     = 3'b011,
        OUT_PINDIRS  = 3'b100,
        OUT_PC       = 3'b101,
        OUT_ISR      = 3'b110,
        OUT_EXEC     = 3'b111
    } outDest_t;

    // MOV destination, bits 7:5
    typedef enum logic [2:0] {
        MOV_PINS     = 3'b000,
        MOV_X        = 3'b001,
        MOV_Y        = 3'b010,
        MOV_PINDIRS  = 3'b011,     // reserved on the RP2040, PINDIRS on the RP2350
        MOV_EXEC     = 3'b100,
        MOV_PC       = 3'b101,
        MOV_ISR      = 3'b110,
        MOV_OSR      = 3'b111
    } movDest_t;

    // MOV operation, bits 4:3. XOR (an extension, not on silicon): destination ^= source, for X, Y, ISR and OSR (any other destination: a plain move);
    // the shift counts of ISR and OSR are left alone
    typedef enum logic [1:0] {
        MOV_OP_NONE    = 2'b00,
        MOV_OP_INVERT  = 2'b01,
        MOV_OP_REVERSE = 2'b10,
        MOV_OP_XOR     = 2'b11
    } movOp_t;

    // SET destination, bits 7:5. CRC (an extension, not on silicon) controls the CRC unit: bit 0 loads the register with crcInit, bit 1 switches the feeding on (1)
    // or off (0), whatever bit 0 says: `set crc, 3` resets and starts, `set crc, 0` stops, `set crc, 2` resumes
    typedef enum logic [2:0] {
        SET_PINS     = 3'b000,
        SET_X        = 3'b001,
        SET_Y        = 3'b010,
        SET_PINDIRS  = 3'b100,
        SET_CRC      = 3'b101
    } setDest_t;
endpackage
