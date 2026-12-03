// Registers of one PIO state machine, as one value: PioEngine holds the current
// state and PioExecute computes the next one.
`default_nettype none

package PioStatePkg;
    import PioIsaPkg::PROG_ADDR_BITS;

    typedef struct packed {
        logic [PROG_ADDR_BITS-1:0] pc;
        logic [31:0] x;
        logic [31:0] y;
        logic [31:0] osr;
        logic [31:0] isr;
        logic [5:0]  osrCount;      // bits shifted out of OSR (32 = OSR empty)
        logic [5:0]  isrCount;      // bits shifted into ISR
        logic [4:0]  delayCnt;      // delay cycles left on the current instruction
        logic        execValid;     // an OUT/MOV EXEC'd instruction is pending
        logic [15:0] execInstr;
        logic        irqWaitActive; // an `irq wait` has set its flag and waits for it to clear
        logic [31:0] crc;           // the CRC unit's register (PioCrc)
        logic        crcOn;         // the unit folds in the bits of IN and OUT (set crc)
    } pioState_t;

    // the state after reset or while the engine is disabled is all zero but osrCount = 32 (PioEngine)
endpackage
