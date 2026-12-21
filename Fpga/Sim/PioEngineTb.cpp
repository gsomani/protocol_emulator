// Testbench for PioEngine, C++ for Verilator (top level PioBlockDut: 19 PioBlocks side by side, one or more per test, see
// Slot below). The programs are written into the blocks' program RAMs before the reset ends (the SPI test loads its own),
// the settings are those each test needs (BlockConfig, PioBlockBench.h), and what connects the blocks (a UART line from
// one engine's pin to another's, two engines sharing their IRQ flags) and the SPI slaves are here in C++. The tests run
// one after the other on one clock and one reset, each with its own checks; the engines of a test stay disabled until the
// test enables them.
//   runIsa          ISA sweep (TestIsaA / TestIsaB)
//   runAuto         autopush / autopull
//   runUartLoop     real UartTx / UartRx programs in loopback at two dividers
//   runFrameErr     UartRx framing error
//   runSpi          SPI master programs loaded into the generic PioBlock
//   runStall        a stalled IN into a full RX FIFO must not shift the ISR
//   runJoin         joinRx: the RX FIFO takes the TX FIFO's 16 words, the TX side reads full and ignores writes
//   runShare        two engines sharing the IRQ flags: one signals the other, a stopped engine follows, set wins over clear
//   runCrc          the CRC unit (CRC-16/USB on OUT, XMODEM on IN with a left shift, CRC-5/USB, odd parity) and the XOR instruction, against Tools/PioCrcModel.py
//   runRel          relative jumps in a 57-word program: forward and backward across address 32, a conditional jump and `out pc` above 31, a wrap above 31
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "ClockBench.h"
#include "PioBlockBench.h"
#include "SpiSlaveModel.h"
#include "VPioBlockDut.h"

namespace {

constexpr double HALF_CLK_NS = 5.0;            // 100 MHz
constexpr double TIMEOUT_NS  = 20000000.0;
constexpr uint32_t SPI_SLAVE_TX = 0x5AC30F81;  // what the SPI slaves send
constexpr uint32_t PINS_A5      = 0xA5;        // the pin levels of the tests that read fixed pins

// The blocks of PioBlockDut and the test each belongs to. The Makefile builds PioBlockDut with N_BLOCKS = N_SLOTS and the
// SM_IDs and FIFO depths below (SM_IDS, FIFO_LOG2); the testbench checks SM_IDS through the smIds port.
enum Slot {
    ISA0, ISA1,                                         // TestIsaA, TestIsaB
    AUTO,                                               // TestAuto
    UART_TX0, UART_RX0, UART_TX1, UART_RX1,             // two UartTx -> UartRx pairs
    FE,                                                 // UartRx, SM_ID 1
    STALL,                                              // `in pins, 8 ; jmp 0`
    SHARE0, SHARE1,                                     // TestShareA (SM_ID 0), TestShareB (SM_ID 1)
    CRC0,                                               // TestCrcA to D and TestXor in CRC0 .. CRC0 + 4, FIFOs of 16 words
    REL = CRC0 + 5,                                     // TestRel
    SPI,                                                // SpiCpha0 / SpiCpha1, loaded by the test
    JOIN,                                               // FIFOs joined (joinRx): TX FIFO 16 words, RX FIFO 4
    N_SLOTS
};
constexpr uint64_t SM_IDS = 1ull << (2 * FE) | 1ull << (2 * SHARE1);

// Empties an RX FIFO one word every other clock, like the monitor processes of the SystemVerilog
// testbench: the read enable is a register, set from what the FIFO showed before the clock edge.
struct Drain {
    bool                  rd = false;      // the read enable register
    std::vector<uint32_t> words;           // the words taken so far

    // at a clock edge: returns the read enable the FIFO sees at this edge
    bool onEdge(bool empty, uint32_t data, bool enabled = true) {
        bool applied = rd;
        rd = enabled && !empty && !applied;
        if (rd) words.push_back(data);
        return applied;
    }
    uint32_t at(size_t i) const { return i < words.size() ? words[i] : 0xFFFFFFFF; }
};

// Feeds a message into a transmitter FIFO one byte at a time (write enable and data are registers).
struct Feeder {
    bool    wr = false;
    uint8_t byte = 0;
    int     sent = 0;
};

class Bench : public ClockBench<VPioBlockDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.rstN = 0;
        configure();
    }

    // write every test's program into its block (one word per clock, all blocks at once)
    void loadPrograms() {
        for (int a = 0; a < PROG_WORDS; a++) {
            for (int s = 0; s < N_SLOTS; s++) {
                if (s == SPI) continue;
                dut.progWrEn[s] = 1;
                dut.progAddr[s] = a;
                dut.progData[s] = program[s].word(a);
            }
            clocks(1);
        }
        for (int s = 0; s < N_SLOTS; s++) dut.progWrEn[s] = 0;
    }

    void runIsa();
    void runAuto();
    void runUartLoop();
    void runFrameErr();
    void runSpi();
    void runStall();
    void runJoin();
    void runShare();
    void runCrc();
    void runRel();

    PioProgram program[N_SLOTS];
    Drain isaDrain[2];
    Drain autoDrain;
    Drain shareDrain[2];
    Drain crcDrain[5];
    Drain relDrain;
    int   shareMismatch = 0;       // clocks in which the two copies of the shared IRQ flags differed
    Drain uartDrain[2];
    Drain spiDrain;
    unsigned csN = 3;              // the SPI chip selects, active low
    spimodel::SpiSlaveModel spiSlave[2] = {{0, SPI_SLAVE_TX}, {1, SPI_SLAVE_TX}};     // CPHA 0 on csN[0], CPHA 1 on csN[1]
    Feeder uartFeed[2];
    const uint8_t uartMsg[6] = {'H', 'e', 'l', 'l', 'o', 0x55};

    static constexpr int UART_CYCLES = 10;   // PIO cycles a bit in UartTx.pio and UartRx.pio

    // independent watch of the TX waveform of UART pair 0 (UART_CYCLES clocks per bit): the first frame
    // must be 'H' = 0x48, LSB first, start low, stop high; it does not rely on the RX engine,
    // so a timing bug common to both cannot hide
    int     wfState = 0;       // 0 off, 1 waiting for the start edge, 2 counting, 3 done
    int     wfCount = 0;
    uint8_t wfByte  = 0;
    bool    wfPrev  = true;

protected:
    // what connects the blocks: the UART lines, the shared IRQ flags, and the SPI bus with its slaves
    bool settle() override {
        bool changed = false;
        for (int p = 0; p < 2; p++) changed |= drive(dut.pinsIn[UART_RX0 + 2 * p], dut.pinsOut[UART_TX0 + 2 * p] & 1);
        changed |= drive(dut.irqExtSet[SHARE0], dut.irqSet[SHARE1]) | drive(dut.irqExtClr[SHARE0], dut.irqClr[SHARE1]);
        changed |= drive(dut.irqExtSet[SHARE1], dut.irqSet[SHARE0]) | drive(dut.irqExtClr[SHARE1], dut.irqClr[SHARE0]);
        // SPI: MOSI = pin 0 (OUT), SCK = pin 1 (side-set), MISO = pin 2 (IN)
        bool mosi = dut.pinsDir[SPI] & dut.pinsOut[SPI] & 1, sck = (dut.pinsDir[SPI] & dut.pinsOut[SPI] & 2) != 0;
        bool m0   = spiSlave[0].update(csN & 1, sck, mosi);
        bool m1   = spiSlave[1].update((csN >> 1) & 1, sck, mosi);
        bool miso = (csN & 1) ? m1 : m0;
        changed |= drive(dut.pinsIn[SPI], static_cast<uint32_t>(miso) << 2 | sck << 1 | mosi);
        return changed;
    }

    void beforeRisingEdge() override {
        // ISA: both RX FIFOs
        for (int g = 0; g < 2; g++) dut.rxRdEn[ISA0 + g] = isaDrain[g].onEdge(dut.rxEmpty[ISA0 + g], dut.rxData[ISA0 + g]);

        // auto
        dut.rxRdEn[AUTO] = autoDrain.onEdge(dut.rxEmpty[AUTO], dut.rxData[AUTO]);

        // shared IRQ flags: both RX FIFOs, and the two copies of the flags must always be equal
        for (int g = 0; g < 2; g++) dut.rxRdEn[SHARE0 + g] = shareDrain[g].onEdge(dut.rxEmpty[SHARE0 + g], dut.rxData[SHARE0 + g]);
        if (dut.irqFlags[SHARE0] != dut.irqFlags[SHARE1]) shareMismatch++;

        // CRC and XOR: five engines
        for (int g = 0; g < 5; g++) dut.rxRdEn[CRC0 + g] = crcDrain[g].onEdge(dut.rxEmpty[CRC0 + g], dut.rxData[CRC0 + g]);

        // relative jumps
        dut.rxRdEn[REL] = relDrain.onEdge(dut.rxEmpty[REL], dut.rxData[REL]);

        // UART loop: transmit feeders and receive drains
        for (int p = 0; p < 2; p++) {
            Feeder &f = uartFeed[p];
            int tx = UART_TX0 + 2 * p, rx = UART_RX0 + 2 * p;
            bool applied = f.wr;
            dut.txWrData[tx] = f.byte;
            dut.txWrEn[tx]   = applied;
            f.wr = dut.enable[tx] && !dut.txFull[tx] && f.sent < 6 && !applied;
            if (f.wr) f.byte = uartMsg[f.sent++];
            dut.rxRdEn[rx] = uartDrain[p].onEdge(dut.rxEmpty[rx], dut.rxData[rx]);
        }
        watchTxWaveform();

        // SPI
        dut.rxRdEn[SPI] = spiDrain.onEdge(dut.rxEmpty[SPI], dut.rxData[SPI], dut.enable[SPI]);
        if (!dut.enable[SPI]) spiDrain.words.clear();
    }

private:
    // the settings of every block, and the programs of all but the SPI block
    void configure() {
        BlockConfig isa;   isa.outCount = 8;  isa.setCount = 5;  isa.sideBase = 8;
        BlockConfig au;    au.outCount = 1;  au.setCount = 1;  au.autoPush = au.autoPull = true;  au.pushThresh = au.pullThresh = 16;
        BlockConfig stall; stall.inShiftRight = false;  stall.autoPush = true;  stall.pushThresh = 16;
        BlockConfig fe;    fe.clkDivInt = 2;  fe.outCount = 1;  fe.setCount = 1;
        BlockConfig rel;   rel.outCount = 1;  rel.setCount = 1;
        BlockConfig crc[5];
        crc[0].crcReflected = true;  crc[0].crcFeedIn = true;  crc[0].crcFeedOut = true;  crc[0].crcPoly = 0x80050000;
        crc[0].crcInit = 0xFFFF0000;  crc[0].crcXorOut = 0xFFFF0000;  crc[0].crcResidue = 0x800D0000;  crc[0].statusSel = 2;  crc[0].autoPull = true;
        crc[1].crcFeedIn = true;  crc[1].crcPoly = 0x10210000;  crc[1].statusSel = 2;  crc[1].inShiftRight = false;
        crc[2].crcReflected = true;  crc[2].crcFeedOut = true;  crc[2].crcPoly = 0x28000000;  crc[2].crcInit = 0xF8000000;
        crc[2].crcXorOut = 0xF8000000;  crc[2].crcResidue = 0x60000000;  crc[2].statusSel = 2;
        crc[3].crcReflected = true;  crc[3].crcFeedOut = true;  crc[3].crcPoly = 0x80000000;  crc[3].crcXorOut = 0x80000000;
        crc[4].pushThresh = 16;

        program[ISA0] = PioProgram::load("TestIsaA");  setBlock(dut, ISA0, program[ISA0], isa);
        program[ISA1] = PioProgram::load("TestIsaB");  setBlock(dut, ISA1, program[ISA1], isa);
        program[AUTO] = PioProgram::load("TestAuto");  setBlock(dut, AUTO, program[AUTO], au);
        for (int p = 0; p < 2; p++) {                   // pair 0 at divider 1, pair 1 at 26 + 77/256 (a fractional divider)
            BlockConfig tx, rx;
            tx.clkDivInt = rx.clkDivInt = p ? 26 : 1;
            tx.clkDivFrac = rx.clkDivFrac = p ? 77 : 0;
            tx.outCount = rx.outCount = 1;
            tx.setCount = rx.setCount = 1;
            tx.pinsOutInit = tx.pinsDirInit = 1;
            program[UART_TX0 + 2 * p] = PioProgram::load("UartTx");  setBlock(dut, UART_TX0 + 2 * p, program[UART_TX0 + 2 * p], tx);
            program[UART_RX0 + 2 * p] = PioProgram::load("UartRx");  setBlock(dut, UART_RX0 + 2 * p, program[UART_RX0 + 2 * p], rx);
        }
        program[FE] = PioProgram::load("UartRx");  setBlock(dut, FE, program[FE], fe);
        program[STALL].words = {0x4008, 0x0000};       // in pins, 8 ; jmp 0
        program[STALL].wrapTop = 1;
        setBlock(dut, STALL, program[STALL], stall);
        program[SHARE0] = PioProgram::load("TestShareA");  setBlock(dut, SHARE0, program[SHARE0], BlockConfig());
        program[SHARE1] = PioProgram::load("TestShareB");  setBlock(dut, SHARE1, program[SHARE1], BlockConfig());
        const char *crcNames[5] = {"TestCrcA", "TestCrcB", "TestCrcC", "TestCrcD", "TestXor"};
        for (int g = 0; g < 5; g++) {
            program[CRC0 + g] = PioProgram::load(crcNames[g]);
            setBlock(dut, CRC0 + g, program[CRC0 + g], crc[g]);
        }
        program[REL] = PioProgram::load("TestRel");  setBlock(dut, REL, program[REL], rel);
        BlockConfig join;  join.joinRx = true;
        program[JOIN].words = {0xE03F, 0xA0C1, 0x8020, 0x0041, 0x0004};  // set x, 31 ; mov isr, x ; push block ; jmp x-- 1 ; jmp 4
        program[JOIN].wrapTop = 4;
        setBlock(dut, JOIN, program[JOIN], join);
        spiProgram[0] = PioProgram::load("SpiCpha0");
        spiProgram[1] = PioProgram::load("SpiCpha1");
        setBlock(dut, SPI, spiProgram[0], spiConfig(1));      // from the reset on: the pins' initial directions count

        for (int s : {int(ISA0), int(ISA1), int(STALL), CRC0 + 0, CRC0 + 1, CRC0 + 2, CRC0 + 3, CRC0 + 4}) dut.pinsIn[s] = PINS_A5;
        dut.pinsIn[FE] = 1;                             // the line of the framing error test idles high
    }

    // the fixed settings of the SPI programs; wrap and side-set come from the program
    static BlockConfig spiConfig(unsigned divider) {
        BlockConfig c;
        c.clkDivInt = divider;
        c.inBase = 2;  c.outBase = 0;  c.outCount = 1;  c.sideBase = 1;
        c.inShiftRight = c.outShiftRight = false;
        c.autoPush = c.autoPull = true;  c.pushThresh = c.pullThresh = 8;
        c.pinsDirInit = 3;
        return c;
    }

    void watchTxWaveform() {
        bool line = dut.pinsOut[UART_TX0] & 1;
        if (wfState == 1) {
            if (wfPrev && !line) { wfState = 2; wfCount = 0; wfByte = 0; }
        } else if (wfState == 2) {
            wfCount++;
            if (wfCount == 3) check("tx start bit", line, 0);
            else if (wfCount > 3 && wfCount <= 3 + 8 * UART_CYCLES && (wfCount - 3) % UART_CYCLES == 0)
                wfByte |= line << ((wfCount - 3) / UART_CYCLES - 1);
            else if (wfCount == 3 + 9 * UART_CYCLES) {
                check("tx frame byte", wfByte, 0x48);
                check("tx stop bit", line, 1);
                wfState = 3;
            }
        }
        wfPrev = line;
    }

    PioProgram spiProgram[2];
};

// FIFOs are cleared while disabled: enable first, then push; the programs block on `pull`.
void Bench::runIsa() {
    static const uint32_t expA[7] = {0x00000015, 0xFFFFFFEA, 0xA8000000, 0x01230000,
                                     0xFFFFFFFF, 0xA5000000, 0x00000007};
    static const uint32_t expB[5] = {0x0000BEEF, 0x0000DEAD, 0x00123456, 0x00000009, 0x00000011};

    dut.enable[ISA0] = dut.enable[ISA1] = 1;
    clocks(1);  dut.txWrEn[ISA1] = 1;  dut.txWrData[ISA1] = 0xDEADBEEF;
    clocks(1);  dut.txWrData[ISA1] = 0x12345678;
    clocks(1);  dut.txWrData[ISA1] = 0x0000E029;
    clocks(1);  dut.txWrEn[ISA1] = 0;
    clocks(300);

    check("isaA count", isaDrain[0].words.size(), 7);
    for (int n = 0; n < 7; n++) check("isaA word", isaDrain[0].at(n), expA[n]);
    check("isaB count", isaDrain[1].words.size(), 5);
    for (int n = 0; n < 5; n++) check("isaB word", isaDrain[1].at(n), expB[n]);
    check("isaB pinsOut", dut.pinsOut[ISA1], 0x0000017F);
    check("isaB pinsDir", dut.pinsDir[ISA1], 0x00000003);
    check("isaB irq", dut.irqFlags[ISA1], 0x40);
}

// Autopush at threshold 16 and autopull across two TX words (TestAuto.pio).
void Bench::runAuto() {
    dut.enable[AUTO] = 1;
    clocks(3);
    dut.txWrEn[AUTO] = 1;  dut.txWrData[AUTO] = 0xCAFEBABE;
    clocks(1);             dut.txWrData[AUTO] = 0x11223344;
    clocks(1);             dut.txWrEn[AUTO] = 0;
    clocks(299);

    check("auto count", autoDrain.words.size(), 4);
    check("auto R0", autoDrain.at(0), 0x1A1A0000);
    check("auto R1", autoDrain.at(1), 0x000000BE);
    check("auto R2", autoDrain.at(2), 0x000000BA);
    check("auto R3", autoDrain.at(3), 0x00000044);
}

// UartTx -> UartRx loopback on two engine pairs: pair 0 at divider 1.0, pair 1 at
// 26 + 77/256, the 16.8 fractional divider (about 115200 baud at 30 MHz with 10 cycles a bit). Also checks the TX waveform directly.
void Bench::runUartLoop() {
    wfState = 1;
    wfPrev  = dut.pinsOut[UART_TX0] & 1;
    for (int s = UART_TX0; s <= UART_RX1; s++) dut.enable[s] = 1;
    clocks(24999);

    check("uartA count", uartDrain[0].words.size(), 6);
    check("uartB count", uartDrain[1].words.size(), 6);
    for (int n = 0; n < 6; n++) {
        check("uartA byte", uartDrain[0].at(n) >> 24, uartMsg[n]);
        check("uartB byte", uartDrain[1].at(n) >> 24, uartMsg[n]);
    }
    check("uart irq A", dut.irqFlags[UART_RX0], 0);
    check("uart irq B", dut.irqFlags[UART_RX1], 0);
    check("tx waveform checked", wfState, 3);
}

// UartRx framing error: a good byte, a byte with a low stop bit (dropped, IRQ flag 4 + SM_ID
// raised), then another good byte. One UART frame at 2 * UART_CYCLES clk per bit (divider 2).
void Bench::runFrameErr() {
    auto sendFrame = [this](uint8_t b, int goodStop) {
        const int bit = 2 * UART_CYCLES;
        dut.pinsIn[FE] = 0;  clocks(bit);
        for (int k = 0; k < 8; k++) { dut.pinsIn[FE] = (b >> k) & 1;  clocks(bit); }
        dut.pinsIn[FE] = goodStop;  clocks(bit);
        dut.pinsIn[FE] = 1;  clocks(2 * bit);
    };

    dut.pinsIn[FE] = 1;
    dut.enable[FE] = 1;  clocks(4);
    sendFrame(0x3C, 1);
    check("fe level after good", dut.rxLevel[FE], 1);
    sendFrame(0xA7, 0);
    check("fe level after bad", dut.rxLevel[FE], 1);
    check("fe irq flag 5", dut.irqFlags[FE], 0x20);
    sendFrame(0x96, 1);
    check("fe level after 2nd good", dut.rxLevel[FE], 2);
}

// SPI master on the generic PioBlock. The assembled SpiCpha0 / SpiCpha1 programs are written
// into the block's program RAM through the write port, then run against a slave model (SpiSlaveModel.h).
// The same block is reloaded and reconfigured for each run, so this also checks that no protocol
// is built into PioBlock. Frames are 8 bits, MSB first, four bytes per run.
void Bench::runSpi() {
    uint32_t masterTx = 0;

    // load program `mode` (0 = SpiCpha0, 1 = SpiCpha1) while the block is disabled
    auto loadProgram = [this](int mode, uint16_t divider) {
        dut.enable[SPI] = 0;
        for (int a = 0; a < 32; a++) {
            delay(1);
            dut.progAddr[SPI] = a;
            dut.progData[SPI] = spiProgram[mode].word(a);
            dut.progWrEn[SPI] = 1;
            clocks(1);
        }
        dut.progWrEn[SPI] = 0;
        setBlock(dut, SPI, spiProgram[mode], spiConfig(divider));
    };

    // run four bytes through the block with the given program and divider
    auto runTransfer = [&](int mode, uint16_t divider, uint32_t txWord) {
        loadProgram(mode, divider);
        masterTx = txWord;
        csN = mode ? 1 : 2;
        dut.enable[SPI] = 1;
        clocks(1);
        for (int k = 0; k < 4; k++) {
            dut.txWrData[SPI] = ((txWord >> (24 - 8 * k)) & 0xFF) << 24;    // frames are left-justified
            dut.txWrEn[SPI] = 1;
            clocks(1);
        }
        dut.txWrEn[SPI] = 0;
        int waitClks = 0;
        while (spiDrain.words.size() < 4 && waitClks < 4000) { clocks(1); waitClks++; }
        clocks(40);
        csN = 3;
        clocks(4);
    };

    auto checkRun = [&](const std::string &name, int mode) {
        check((name + " rx count").c_str(), spiDrain.words.size(), 4);
        for (int k = 0; k < 4; k++)
            check((name + " miso byte").c_str(), spiDrain.at(k), (SPI_SLAVE_TX >> (24 - 8 * k)) & 0xFF);
        check((name + " mosi bytes").c_str(), spiSlave[mode].rx, masterTx);
        check((name + " sck idle").c_str(), (dut.pinsDir[SPI] & dut.pinsOut[SPI] & 2) != 0, 0);
    };

    runTransfer(0, 4, 0xA53CFF00);  checkRun("spi mode0 div4", 0);
    runTransfer(1, 4, 0x12345678);  checkRun("spi mode1 div4", 1);
    runTransfer(0, 2, 0xDEADBEEF);  checkRun("spi mode0 div2", 0);
    runTransfer(1, 2, 0x0F1E2D3C);  checkRun("spi mode1 div2", 1);
}

// Autopush into a full RX FIFO: the stalled IN must not keep shifting the ISR. The program is
// `in pins, 8 ; jmp 0` with autopush at 16 bits and pins held at 0xA5, so every pushed word is
// 0x0000A5A5. Nobody reads the RX FIFO until it is full and the engine has been stalled for a
// while; then the FIFO is drained slowly and every word, including the ones pushed after the
// stall, must still be 0x0000A5A5 (an engine that shifts while stalled pushes 0xA5A5A5A5).
void Bench::runStall() {
    clocks(1);
    dut.enable[STALL] = 1;
    clocks(300);                                  // FIFO full, engine stalled on the push
    check("rx full", dut.rxLevel[STALL], 4);

    // drain slowly: eight words, the last four pushed after the stall
    for (int i = 0; i < 8; i++) {
        uint32_t word  = dut.rxData[STALL];         // what the FIFO showed before the next edge
        uint32_t empty = dut.rxEmpty[STALL];
        clocks(1);
        check("pushed word not empty", empty, 0);
        check("pushed word", word, 0x0000A5A5);
        dut.rxRdEn[STALL] = 1;  clocks(1);  dut.rxRdEn[STALL] = 0;
        clocks(30);
    }
}

// FJOIN_RX: the program pushes 31, 30, .. 0. With the FIFOs joined the RX FIFO is the TX FIFO's memory: 16 words go in before the
// push stalls (4 would without the join), the TX side reads full with level 0, and a word written to it while joined is not taken
// (on the chip the host link refuses it with status 6). Then all 32 words come out in order.
void Bench::runJoin() {
    dut.enable[JOIN] = 1;
    clocks(200);
    check("joined: RX level", dut.rxLevel[JOIN], 16);
    check("joined: TX full", dut.txFull[JOIN], 1);
    check("joined: TX level", dut.txLevel[JOIN], 0);
    dut.txWrData[JOIN] = 0xDEADBEEF;
    dut.txWrEn[JOIN] = 1;  clocks(1);  dut.txWrEn[JOIN] = 0;
    check("joined: a TX write is not taken", dut.rxLevel[JOIN], 16);
    for (uint32_t expected = 31;; expected--) {
        for (int c = 0; c < 20 && dut.rxEmpty[JOIN]; c++) clocks(1);
        check("joined: word there", dut.rxEmpty[JOIN], 0);
        check("joined: word", dut.rxData[JOIN], expected);
        dut.rxRdEn[JOIN] = 1;  clocks(1);  dut.rxRdEn[JOIN] = 0;
        clocks(2);
        if (expected == 0) break;
    }
    clocks(20);
    check("joined: RX empty after 32 words", dut.rxEmpty[JOIN], 1);
    dut.enable[JOIN] = 0;
}

// Two engines that share the IRQ flags (TestShareA on engine 0, TestShareB on engine 1; the flags are not part of either engine alone).
//  1. only engine 0 runs: it sets flags 4 and 2, and the copy of the stopped engine 1 follows (0x14 in both);
//  2. engine 1 starts: it clears flag 4, consumes flag 2 (`wait 1 irq 2` clears it), pushes 9 and sets flag 4 rel = 5; engine 0 consumes flag 5, pushes 2 and
//     sets flag 7: the flags end as 0x80 in both;
//  3. both stop and start again in the same clock: engine 0 sets flag 4 in the very cycle engine 1 clears it: set wins, so the flags end as 0x90.
// The flags are only reset by the reset, not by stopping an engine, as on silicon.
void Bench::runShare() {
    dut.enable[SHARE0] = 1;
    clocks(60);
    check("share phase 1 flags 0", dut.irqFlags[SHARE0], 0x14);
    check("share phase 1 flags 1", dut.irqFlags[SHARE1], 0x14);
    check("share phase 1 engine 0 words", shareDrain[0].words.size(), 1);

    dut.enable[SHARE1] = 1;
    clocks(100);
    check("share phase 2 flags 0", dut.irqFlags[SHARE0], 0x80);
    check("share phase 2 flags 1", dut.irqFlags[SHARE1], 0x80);
    check("share phase 2 engine 0 words", shareDrain[0].words.size(), 2);
    check("share phase 2 engine 1 words", shareDrain[1].words.size(), 1);

    dut.enable[SHARE0] = dut.enable[SHARE1] = 0;
    clocks(10);
    dut.enable[SHARE0] = dut.enable[SHARE1] = 1;
    clocks(100);
    check("share phase 3 flags 0", dut.irqFlags[SHARE0], 0x90);
    check("share phase 3 flags 1", dut.irqFlags[SHARE1], 0x90);

    check("share engine 0 count", shareDrain[0].words.size(), 4);
    check("share engine 0 R0", shareDrain[0].at(0), 1);   check("share engine 0 R1", shareDrain[0].at(1), 2);
    check("share engine 0 R2", shareDrain[0].at(2), 1);   check("share engine 0 R3", shareDrain[0].at(3), 2);
    check("share engine 1 count", shareDrain[1].words.size(), 2);
    check("share engine 1 R0", shareDrain[1].at(0), 9);   check("share engine 1 R1", shareDrain[1].at(1), 9);
    check("share copies differed in", shareMismatch, 0);
}

// The CRC unit and XOR, five engines at once (slots CRC0 to CRC0 + 4, programs TestCrcA to D and TestXor). The expected words are the ones Tools/PioCrcModel.py gives (and
// that PioCrcModelTest.py checks against zlib, binascii and the USB CRC functions): the CRC-16/USB of "123456789" is B4C8, the CRC-16/XMODEM 31C3 (read left-aligned: 31C30000), the status `CRC good`
// is all ones after the data and its CRC and 0 after one more byte or a wrong CRC, the CRC value shifted into the ISR by `in crc`, a stopped unit that does not move and one that
// resumes without reloading, a reload of the init value; CRC-5/USB of the field 1A5 is 18 as PioUsb.crc5 computes it; odd parity bits; and the XOR instruction on X, OSR and ISR.
void Bench::runCrc() {
    static const std::vector<uint32_t> tx[5] = {
        {0x34333231, 0x38373635, 0xAAB4C839, 0x00000000},
        {0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0xFF, 0x31, 0xC3},
        {0x1A5, 0x18, 0x1A5, 0x19},
        {0xA5, 0x07, 0xFF, 0x80, 0x00010001},
        {0x12345678},
    };
    static const std::vector<uint32_t> expect[5] = {
        {0xB4C8, 0xFFFFFFFF, 0x0, 0x0E000000, 0x400E, 0x7B81, 0x0},
        {0x31C30000, 0x31C30000, 0xFFFFFFFF},
        {0x18, 0xFFFFFFFF, 0x0},
        {1, 0, 1, 0, 1},
        {22, 0x40, 0x40160000, 0xB0, 0},
    };
    static const char *const name[5] = {"crc16usb", "xmodem", "crc5usb", "parity", "xor"};
    for (int g = 0; g < 5; g++) dut.enable[CRC0 + g] = 1;
    clocks(3);
    for (size_t w = 0; w < 12; w++) {
        for (int g = 0; g < 5; g++) {
            dut.txWrEn[CRC0 + g] = w < tx[g].size();
            if (w < tx[g].size()) dut.txWrData[CRC0 + g] = tx[g][w];
        }
        clocks(1);
    }
    for (int g = 0; g < 5; g++) dut.txWrEn[CRC0 + g] = 0;
    clocks(800);
    for (int g = 0; g < 5; g++) {
        check((std::string(name[g]) + " count").c_str(), crcDrain[g].words.size(), expect[g].size());
        for (size_t n = 0; n < expect[g].size(); n++) check((std::string(name[g]) + " word " + std::to_string(n)).c_str(), crcDrain[g].at(n), expect[g][n]);
    }
}

// Relative jumps (TestRel.pio, assembled with `; PioToHex: relative`, 57 words): every region a jump has to skip is filled with `set x, 31`, so a wrong target
// changes a later push. The engine reads one TX word, 46, for `out pc, 6`: a jump to an address above 31, which silicon's 5 bits cannot reach.
void Bench::runRel() {
    dut.enable[REL] = 1;
    clocks(3);
    dut.txWrEn[REL] = 1;  dut.txWrData[REL] = 46;
    clocks(1);            dut.txWrEn[REL] = 0;
    clocks(300);

    static const uint32_t expect[10] = {7, 2, 1, 0, 0, 9, 3, 2, 1, 0};
    check("rel count", relDrain.words.size(), 10);
    for (int n = 0; n < 10; n++) check("rel word", relDrain.at(n), expect[n]);
}

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(5);
    t.loadPrograms();
    t.check("PioBlockDut built with the slots of this testbench (SM_IDS)", static_cast<uint32_t>(t.dut.smIds != SM_IDS), 0);
    t.dut.rstN = 1;
    t.runIsa();
    t.runAuto();
    t.runUartLoop();
    t.runFrameErr();
    t.runSpi();
    t.runStall();
    t.runJoin();
    t.runShare();
    t.runCrc();
    t.runRel();

    return t.finish("PASS: PioEngine testbench");
}
