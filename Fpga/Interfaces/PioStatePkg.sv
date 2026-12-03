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

    // after reset or while the engine is disabled
    localparam pioState_t STATE_RESET = '{
        pc: '0, x: '0, y: '0, osr: '0, isr: '0,
        osrCount: 32, isrCount: '0, delayCnt: '0,
        execValid: 1'b0, execInstr: '0, irqWaitActive: 1'b0, crc: '0, crcOn: 1'b0
    };
endpackage
