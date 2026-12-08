// Testbench for PioEngine, C++ for Verilator (top level PioEngineDut, which holds the six test
// designs; see PioEngine<Test>Dut.sv). The tests run one after the other on one clock and one
// reset, each with its own checks; the engines of a test stay disabled until the test enables them.
//   runIsa          ISA sweep (TestIsaA / TestIsaB)
//   runAuto         autopush / autopull
//   runUartLoop     real UartTx / UartRx programs in loopback at two dividers
//   runFrameErr     UartRx framing error
//   runSpi          SPI master programs loaded into the generic PioBlock
//   runStall        a stalled IN into a full RX FIFO must not shift the ISR
//   runShare        two engines sharing the IRQ flags: one signals the other, a stopped engine follows, set wins over clear
//   runCrc          the CRC unit (CRC-16/USB on OUT, XMODEM on IN with a left shift, CRC-5/USB, odd parity) and the XOR instruction, against Tools/PioCrcModel.py
//   runRel          relative jumps in a 57-word program: forward and backward across address 32, a conditional jump and `out pc` above 31, a wrap above 31
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "ClockBench.h"
#include "SpiSlaveModel.h"
#include "VPioEngineDut.h"

namespace {

constexpr double HALF_CLK_NS = 5.0;            // 100 MHz
constexpr double TIMEOUT_NS  = 20000000.0;
constexpr uint32_t SPI_SLAVE_TX = 0x5AC30F81;  // what the SPI slaves send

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

class Bench : public ClockBench<VPioEngineDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.rstN = 0;
        dut.spiCsN = 3;
    }

    void runIsa();
    void runAuto();
    void runUartLoop();
    void runFrameErr();
    void runSpi();
    void runStall();
    void runShare();
    void runCrc();
    void runRel();

    Drain isaDrain[2];
    Drain autoDrain;
    Drain shareDrain[2];
    Drain crcDrain[5];
    Drain relDrain;
    int   shareMismatch = 0;       // clocks in which the two copies of the shared IRQ flags differed
    Drain uartDrain[2];
    Drain spiDrain;
    spimodel::SpiSlaveModel spiSlave[2] = {{0, SPI_SLAVE_TX}, {1, SPI_SLAVE_TX}};     // CPHA 0 on csN[0], CPHA 1 on csN[1]
    Feeder uartFeed[2];
    const uint8_t uartMsg[6] = {'H', 'e', 'l', 'l', 'o', 0x55};

    // independent watch of the TX waveform of UART pair 0 (8 clocks per bit): the first frame
    // must be 'H' = 0x48, LSB first, start low, stop high; it does not rely on the RX engine,
    // so a timing bug common to both cannot hide
    int     wfState = 0;       // 0 off, 1 waiting for the start edge, 2 counting, 3 done
    int     wfCount = 0;
    uint8_t wfByte  = 0;
    bool    wfPrev  = true;

protected:
    // the SPI slaves on the bus of the SPI test; MISO comes from the selected one
    bool settle() override {
        bool m0   = spiSlave[0].update(dut.spiCsN & 1, dut.spiSck, dut.spiMosi);
        bool m1   = spiSlave[1].update((dut.spiCsN >> 1) & 1, dut.spiSck, dut.spiMosi);
        bool miso = (dut.spiCsN & 1) ? m1 : m0;
        if (dut.spiMiso == miso) return false;
        dut.spiMiso = miso;
        return true;
    }

    void beforeRisingEdge() override {
        // ISA: both RX FIFOs
        dut.isaRxRd = (isaDrain[0].onEdge(dut.isaRxEmpty & 1, dut.isaRxData0) ? 1 : 0)
                    | (isaDrain[1].onEdge((dut.isaRxEmpty >> 1) & 1, dut.isaRxData1) ? 2 : 0);

        // auto
        dut.autoRdEn = autoDrain.onEdge(dut.autoRxEmpty, dut.autoRxData);

        // shared IRQ flags: both RX FIFOs, and the two copies of the flags must always be equal
        dut.shareRxRd = (shareDrain[0].onEdge(dut.shareRxEmpty & 1, dut.shareRxData0) ? 1 : 0)
                      | (shareDrain[1].onEdge((dut.shareRxEmpty >> 1) & 1, dut.shareRxData1) ? 2 : 0);
        if (dut.shareIrq0 != dut.shareIrq1) shareMismatch++;

        // CRC and XOR: five engines
        {
            uint32_t rd = 0;
            for (int g = 0; g < 5; g++) {
                if (crcDrain[g].onEdge((dut.crcRxEmpty >> g) & 1, dut.crcRxData[g])) rd |= 1u << g;
            }
            dut.crcRxRd = rd;
        }

        // relative jumps
        dut.relRdEn = relDrain.onEdge(dut.relRxEmpty, dut.relRxData);

        // UART loop: transmit feeders and receive drains
        {
            uint8_t txWr = 0;
            for (int p = 0; p < 2; p++) {
                Feeder &f = uartFeed[p];
                bool applied = f.wr;
                (p == 0 ? dut.uartTxByte0 : dut.uartTxByte1) = f.byte;
                if (applied) txWr |= 1 << p;
                bool full = (dut.uartTxFull >> p) & 1;
                bool en   = (dut.uartEn >> p) & 1;
                f.wr = en && !full && f.sent < 6 && !applied;
                if (f.wr) f.byte = uartMsg[f.sent++];
            }
            dut.uartTxWr = txWr;
            dut.uartRxRd = (uartDrain[0].onEdge(dut.uartRxEmpty & 1, dut.uartRxWord0) ? 1 : 0)
                         | (uartDrain[1].onEdge((dut.uartRxEmpty >> 1) & 1, dut.uartRxWord1) ? 2 : 0);
            watchTxWaveform();
        }

        // SPI
        dut.spiRxRdEn = spiDrain.onEdge(dut.spiRxEmpty, dut.spiRxData, dut.spiEnable);
        if (!dut.spiEnable) spiDrain.words.clear();
    }

private:
    void watchTxWaveform() {
        bool line = dut.uartLine & 1;
        if (wfState == 1) {
            if (wfPrev && !line) { wfState = 2; wfCount = 0; wfByte = 0; }
        } else if (wfState == 2) {
            wfCount++;
            if (wfCount == 3) check("tx start bit", line, 0);
            else if (wfCount > 3 && wfCount <= 67 && (wfCount - 3) % 8 == 0)
                wfByte |= line << ((wfCount - 3) / 8 - 1);
            else if (wfCount == 75) {
                check("tx frame byte", wfByte, 0x48);
                check("tx stop bit", line, 1);
                wfState = 3;
            }
        }
        wfPrev = line;
    }
};

// FIFOs are cleared while disabled: enable first, then push; the programs block on `pull`.
void Bench::runIsa() {
    static const uint32_t expA[7] = {0x00000015, 0xFFFFFFEA, 0xA8000000, 0x01230000,
                                     0xFFFFFFFF, 0xA5000000, 0x00000007};
    static const uint32_t expB[5] = {0x0000BEEF, 0x0000DEAD, 0x00123456, 0x00000009, 0x00000011};

    dut.isaEn = 3;
    clocks(1);  dut.isaTxWr = 2;  dut.isaTxData1 = 0xDEADBEEF;
    clocks(1);  dut.isaTxData1 = 0x12345678;
    clocks(1);  dut.isaTxData1 = 0x0000E029;
    clocks(1);  dut.isaTxWr = 0;
    clocks(300);

    check("isaA count", isaDrain[0].words.size(), 7);
    for (int n = 0; n < 7; n++) check("isaA word", isaDrain[0].at(n), expA[n]);
    check("isaB count", isaDrain[1].words.size(), 5);
    for (int n = 0; n < 5; n++) check("isaB word", isaDrain[1].at(n), expB[n]);
    check("isaB pinsOut", dut.isaOut1, 0x0000017F);
    check("isaB pinsDir", dut.isaDir1, 0x00000003);
    check("isaB irq", dut.isaIrq1, 0x40);
}

// Autopush at threshold 16 and autopull across two TX words (TestAuto.pio).
void Bench::runAuto() {
    dut.autoEn = 1;
    clocks(3);
    dut.autoWrEn = 1;  dut.autoWrData = 0xCAFEBABE;
    clocks(1);         dut.autoWrData = 0x11223344;
    clocks(1);         dut.autoWrEn = 0;
    clocks(299);

    check("auto count", autoDrain.words.size(), 4);
    check("auto R0", autoDrain.at(0), 0x1A1A0000);
    check("auto R1", autoDrain.at(1), 0x000000BE);
    check("auto R2", autoDrain.at(2), 0x000000BA);
    check("auto R3", autoDrain.at(3), 0x00000044);
}

// UartTx -> UartRx loopback on two engine pairs: pair 0 at divider 1.0, pair 1 at
// 29 + 76/256 (115200 baud at 27 MHz). Also checks the TX waveform directly.
void Bench::runUartLoop() {
    wfState = 1;
    wfPrev  = dut.uartLine & 1;
    dut.uartEn = 3;
    clocks(19999);

    check("uartA count", uartDrain[0].words.size(), 6);
    check("uartB count", uartDrain[1].words.size(), 6);
    for (int n = 0; n < 6; n++) {
        check("uartA byte", uartDrain[0].at(n) >> 24, uartMsg[n]);
        check("uartB byte", uartDrain[1].at(n) >> 24, uartMsg[n]);
    }
    check("uart irq A", dut.uartRxIrq0, 0);
    check("uart irq B", dut.uartRxIrq1, 0);
    check("tx waveform checked", wfState, 3);
}

// UartRx framing error: a good byte, a byte with a low stop bit (dropped, IRQ flag 4 + SM_ID
// raised), then another good byte. One UART frame at 16 clk per bit (divider 2 * 8 cycles/bit).
void Bench::runFrameErr() {
    auto sendFrame = [this](uint8_t b, int goodStop) {
        dut.frameErrLine = 0;  clocks(16);
        for (int k = 0; k < 8; k++) { dut.frameErrLine = (b >> k) & 1;  clocks(16); }
        dut.frameErrLine = goodStop;  clocks(16);
        dut.frameErrLine = 1;  clocks(32);
    };

    dut.frameErrLine = 1;
    dut.frameEn = 1;  clocks(4);
    sendFrame(0x3C, 1);
    check("fe level after good", dut.frameRxLevel, 1);
    sendFrame(0xA7, 0);
    check("fe level after bad", dut.frameRxLevel, 1);
    check("fe irq flag 5", dut.frameIrq, 0x20);
    sendFrame(0x96, 1);
    check("fe level after 2nd good", dut.frameRxLevel, 2);
}

// SPI master on the generic PioBlock. The assembled SpiCpha0 / SpiCpha1 programs are written
// into the block's program RAM through the write port, then run against a slave model (SpiSlaveModel.h).
// The same block is reloaded and reconfigured for each run, so this also checks that no protocol
// is built into PioBlock. Frames are 8 bits, MSB first, four bytes per run.
void Bench::runSpi() {
    uint32_t masterTx = 0;

    // load program `mode` (0 = SpiCpha0, 1 = SpiCpha1) while the block is disabled
    auto loadProgram = [this](int mode) {
        dut.spiEnable = 0;
        for (int a = 0; a < 32; a++) {
            dut.spiRomAddr = a;
            delay(1);
            dut.spiProgAddr = a;
            dut.spiProgData = mode ? dut.spiInstr1 : dut.spiInstr0;
            dut.spiProgWrEn = 1;
            clocks(1);
        }
        dut.spiProgWrEn = 0;
        dut.spiWrapBottom     = mode ? dut.spiWrapB1 : dut.spiWrapB0;
        dut.spiWrapTop        = mode ? dut.spiWrapT1 : dut.spiWrapT0;
        dut.spiSideSetCount   = mode ? dut.spiSideCount1 : dut.spiSideCount0;
        dut.spiSideSetOpt     = mode ? dut.spiSideOpt1 : dut.spiSideOpt0;
        dut.spiSideSetPindirs = mode ? dut.spiSidePin1 : dut.spiSidePin0;
    };

    // run four bytes through the block with the given program and divider
    auto runTransfer = [&](int mode, uint16_t divider, uint32_t txWord) {
        loadProgram(mode);
        dut.spiClkDivInt = divider;
        masterTx = txWord;
        dut.spiCsN = mode ? 1 : 2;
        dut.spiEnable = 1;
        clocks(1);
        for (int k = 0; k < 4; k++) {
            dut.spiTxWrData = ((txWord >> (24 - 8 * k)) & 0xFF) << 24;    // frames are left-justified
            dut.spiTxWrEn = 1;
            clocks(1);
        }
        dut.spiTxWrEn = 0;
        int waitClks = 0;
        while (spiDrain.words.size() < 4 && waitClks < 4000) { clocks(1); waitClks++; }
        clocks(40);
        dut.spiCsN = 3;
        clocks(4);
    };

    auto checkRun = [&](const std::string &name, int mode) {
        check((name + " rx count").c_str(), spiDrain.words.size(), 4);
        for (int k = 0; k < 4; k++)
            check((name + " miso byte").c_str(), spiDrain.at(k), (SPI_SLAVE_TX >> (24 - 8 * k)) & 0xFF);
        check((name + " mosi bytes").c_str(), spiSlave[mode].rx, masterTx);
        check((name + " sck idle").c_str(), dut.spiSck, 0);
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
    dut.stallEn = 1;
    clocks(300);                                  // FIFO full, engine stalled on the push
    check("rx full", dut.stallRxLevel, 4);

    // drain slowly: eight words, the last four pushed after the stall
    for (int i = 0; i < 8; i++) {
        uint32_t word  = dut.stallRxData;         // what the FIFO showed before the next edge
        uint32_t empty = dut.stallRxEmpty;
        clocks(1);
        check("pushed word not empty", empty, 0);
        check("pushed word", word, 0x0000A5A5);
        dut.stallRdEn = 1;  clocks(1);  dut.stallRdEn = 0;
        clocks(30);
    }
}

// Two engines that share the IRQ flags (TestShareA on engine 0, TestShareB on engine 1; the flags are not part of either engine alone).
//  1. only engine 0 runs: it sets flags 4 and 2, and the copy of the stopped engine 1 follows (0x14 in both);
//  2. engine 1 starts: it clears flag 4, consumes flag 2 (`wait 1 irq 2` clears it), pushes 9 and sets flag 4 rel = 5; engine 0 consumes flag 5, pushes 2 and
//     sets flag 7: the flags end as 0x80 in both;
//  3. both stop and start again in the same clock: engine 0 sets flag 4 in the very cycle engine 1 clears it: set wins, so the flags end as 0x90.
// The flags are only reset by the reset, not by stopping an engine, as on silicon.
void Bench::runShare() {
    dut.shareEn = 1;
    clocks(60);
    check("share phase 1 flags 0", dut.shareIrq0, 0x14);
    check("share phase 1 flags 1", dut.shareIrq1, 0x14);
    check("share phase 1 engine 0 words", shareDrain[0].words.size(), 1);

    dut.shareEn = 3;
    clocks(100);
    check("share phase 2 flags 0", dut.shareIrq0, 0x80);
    check("share phase 2 flags 1", dut.shareIrq1, 0x80);
    check("share phase 2 engine 0 words", shareDrain[0].words.size(), 2);
    check("share phase 2 engine 1 words", shareDrain[1].words.size(), 1);

    dut.shareEn = 0;
    clocks(10);
    dut.shareEn = 3;
    clocks(100);
    check("share phase 3 flags 0", dut.shareIrq0, 0x90);
    check("share phase 3 flags 1", dut.shareIrq1, 0x90);

    check("share engine 0 count", shareDrain[0].words.size(), 4);
    check("share engine 0 R0", shareDrain[0].at(0), 1);   check("share engine 0 R1", shareDrain[0].at(1), 2);
    check("share engine 0 R2", shareDrain[0].at(2), 1);   check("share engine 0 R3", shareDrain[0].at(3), 2);
    check("share engine 1 count", shareDrain[1].words.size(), 2);
    check("share engine 1 R0", shareDrain[1].at(0), 9);   check("share engine 1 R1", shareDrain[1].at(1), 9);
    check("share copies differed in", shareMismatch, 0);
}

// The CRC unit and XOR, five engines at once (PioEngineCrcDut, programs TestCrcA to D and TestXor). The expected words are the ones Tools/PioCrcModel.py gives (and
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
    dut.crcEn = 0x1F;
    clocks(3);
    for (size_t w = 0; w < 12; w++) {
        uint32_t wr = 0;
        for (int g = 0; g < 5; g++) {
            if (w < tx[g].size()) {
                wr |= 1u << g;
                dut.crcTxData[g] = tx[g][w];
            }
        }
        dut.crcTxWr = wr;
        clocks(1);
    }
    dut.crcTxWr = 0;
    clocks(800);
    for (int g = 0; g < 5; g++) {
        check((std::string(name[g]) + " count").c_str(), crcDrain[g].words.size(), expect[g].size());
        for (size_t n = 0; n < expect[g].size(); n++) check((std::string(name[g]) + " word " + std::to_string(n)).c_str(), crcDrain[g].at(n), expect[g][n]);
    }
}

// Relative jumps (TestRel.pio, assembled with `; PioToHex: relative`, 57 words): every region a jump has to skip is filled with `set x, 31`, so a wrong target
// changes a later push. The engine reads one TX word, 46, for `out pc, 6`: a jump to an address above 31, which silicon's 5 bits cannot reach.
void Bench::runRel() {
    dut.relEn = 1;
    clocks(3);
    dut.relWrEn = 1;  dut.relWrData = 46;
    clocks(1);        dut.relWrEn = 0;
    clocks(300);

    static const uint32_t expect[10] = {7, 2, 1, 0, 0, 9, 3, 2, 1, 0};
    check("rel count", relDrain.words.size(), 10);
    for (int n = 0; n < 10; n++) check("rel word", relDrain.at(n), expect[n]);
}

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(5);
    t.dut.rstN = 1;
    t.runIsa();
    t.runAuto();
    t.runUartLoop();
    t.runFrameErr();
    t.runSpi();
    t.runStall();
    t.runShare();
    t.runCrc();
    t.runRel();

    return t.finish("PASS: PioEngine testbench");
}
