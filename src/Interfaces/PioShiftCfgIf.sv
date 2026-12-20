// Shift control of the ISR and OSR (direction, autopush/autopull and thresholds),
// the source of MOV ... STATUS, and the settings of the CRC unit (PioCrc).
`default_nettype none

interface PioShiftCfgIf;
    logic        inShiftRight;
    logic        outShiftRight;
    logic        autoPush;
    logic        autoPull;
    logic [4:0]  pushThresh;        // 0 means 32
    logic [4:0]  pullThresh;
    logic        joinRx;            // FJOIN_RX: the TX FIFO's memory serves as the RX FIFO, the TX FIFO is unused (PioEngine)

    logic [1:0]  statusSel;         // 0 = TX level < statusN, 1 = RX level < statusN, 2 = the CRC register equals crcResidue
    logic [3:0]  statusN;

    // CRC unit (PioCrc): a shift register that folds in the bits of every IN and OUT of 1, 2, 4 or 8 bits (feedIn, feedOut) while it is switched on (set crc). The four numbers
    // are in the engine's domain: left-aligned in 32 bits, a reflected CRC's bit-reversed (the load frame carries them like that: PioFrame.py converts them)
    logic        crcReflected;      // the CRC is reflected: `mov x, crc` reads the register bit-reversed (right-aligned); otherwise as it is (left-aligned)
    logic        crcFeedIn;
    logic        crcFeedOut;
    logic [31:0] crcPoly, crcInit, crcXorOut, crcResidue;

    modport regs (output inShiftRight, outShiftRight, autoPush, autoPull, pushThresh, pullThresh, joinRx, statusSel, statusN,
                         crcReflected, crcFeedIn, crcFeedOut, crcPoly, crcInit, crcXorOut, crcResidue);
    modport user (input  inShiftRight, outShiftRight, autoPush, autoPull, pushThresh, pullThresh, joinRx, statusSel, statusN,
                         crcReflected, crcFeedIn, crcFeedOut, crcPoly, crcInit, crcXorOut, crcResidue);
endinterface
