// The Tiny Tapeout ASIC top level (tt_um_pioEmulator: the 10BASE-T PHY at 60 MHz on the chip clock, the engines on half of it)
// with the PHY on (ui[7]): load the transmit MAC (EthMacTX on engine 0) and the receive MAC (EthMacRX on engine 1) over the
// UART pin, push the words of a frame, and check that nothing goes on the line until the go (a host-link frame that sets IRQ
// flag 0), and then exactly that frame: the frames of Tools/PioEthernet.py script with PIO_TARGET=asic (Build/FramesAsic/Eth_*),
// two short ones (the chip's 16-word receive FIFO holds a frame of at most 47 bytes). An independent decoder of the pads
// (ManchesterLineCheck.h) checks the line: every bit, the start of idle, link pulses in between, no line errors.
//
// The pair is looped back into the receiver (PioAsicEthernetDut), and the receive MAC sends what the PHY passes on to the
// host: after each frame the bench reads its RX words, decodes them (the format is in EthMacRX.pio) and checks they are the
// frame after the SFD, nibble for nibble, and nothing else. Every RX word goes to Build/EthernetAsicRxWords.txt, from which
// Tools/PioEthernet.py decode finds the frames and checks their FCS.
//
// The MII crosses between the PHY's clock (60 MHz) and the core's (30 MHz): the bench measures, in PHY clocks, how long after
// a rise of TX_CLK the core's TXD and TX_EN change, and checks it is at most MAX_MII_DELAY (TX_CLK rises every 24 PHY clocks).
//
// C++ testbench for Verilator (top level PioAsicEthernetDut).
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "EthMacWords.h"
#include "HostLink.h"
#include "ManchesterLineCheck.h"
#include "VPioAsicEthernetDut.h"

namespace {

constexpr double  HALF_CLK_NS   = 25.0 / 3.0;   // the chip clock, 60 MHz

constexpr int     MAX_MII_DELAY = 22;          // PHY clocks from a TX_CLK rise to a change of TXD or TX_EN (TX_CLK rises every 24)
constexpr int64_t FRAME_WAIT    = 1000000;     // chip clocks to wait for a frame on the line after the go (17 ms)

class Bench : public HostLinkBench<VPioAsicEthernetDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, 1e9, UART_BIT_NS, 6000000) {
        dut.rst_n = 0;
    }

    ManchesterLineCheck line;
    int64_t clock120 = 0;                      // rising edges of the chip clock, the PHY's
    int64_t lastRiseTX = -1;                   // clock of the last TX_CLK rise
    int     maxDelay = 0, lateChanges = 0, miiChanges = 0, bothHigh = 0;

protected:
    bool settle() override {
        HostLinkBench::settle();
        if (dut.clk && !last120) sample120();
        last120 = dut.clk;
        return false;
    }

private:
    uint8_t lastClockTX = 1, last120 = 0;
    uint8_t lastMII = 0;

    // just after every rise of the PHY's clock: the line, and the MII signals
    void sample120() {
        clock120++;
        int level = dut.plusTD ? (dut.minusTD ? 0 : +1) : (dut.minusTD ? -1 : 0);
        if (dut.plusTD && dut.minusTD) bothHigh++;
        line.sample(clock120, level);
        if (dut.clockTX && !lastClockTX) lastRiseTX = clock120;
        lastClockTX = dut.clockTX;
        const uint8_t mii = static_cast<uint8_t>(dut.enableTX << 4 | dut.dataTX);
        if (mii != lastMII && lastRiseTX >= 0) {
            const int delay = static_cast<int>(clock120 - lastRiseTX);
            miiChanges++;
            if (delay > maxDelay) maxDelay = delay;
            if (delay > MAX_MII_DELAY) lateChanges++;
        }
        lastMII = mii;
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    const std::vector<LineFrame> expected = readExpected(FRAME_DIR "Eth_frames.txt");
    t.check("frames in Eth_frames.txt", expected.size(), 2);
    t.loadFrames({"EthMacTXLoad", "EthMacRXLoad", "Eth_go", "Eth_go1"});
    enum { LOAD_MAC, LOAD_RX, GO, GO_ENGINE1, FIRST_DATA };
    std::FILE *rxFile = std::fopen("Build/EthernetAsicRxWords.txt", "w");
    if (!rxFile) {
        std::puts("FAIL: cannot write Build/EthernetAsicRxWords.txt");
        return 1;
    }
    int dataFrames = 0;
    for (const LineFrame &f : expected) dataFrames += f.dataFrames;
    for (int k = 0; k < dataFrames; k++) t.readFrameFile(FIRST_DATA + k, FRAME_DIR "Eth_" + std::to_string(k) + ".hex");

    t.clocks(30);                              // the core's reset comes after the divided clock has run (ClockHalf)
    t.dut.rst_n = 1;
    t.clocks(60);
    t.sendSlot(LOAD_MAC, "load EthMacTX");
    t.sendSlot(LOAD_RX, "load EthMacRX");
    // a stray go before any frame: the flag stays set (nothing clears it), and EthMacTX must not take it for the first frame's go
    t.sendSlot(GO, "stray go");

    int slot = FIRST_DATA;
    for (size_t n = 0; n < expected.size(); n++) {
        const LineFrame &f = expected[n];
        const size_t before = t.line.frames.size();
        for (int k = 0; k < f.dataFrames; k++) t.sendSlot(slot++, "frame words");
        t.clocks(20000);
        t.check("no frame before the go", t.line.frames.size(), before);
        t.check("TX_EN low before the go", t.dut.enableTX, 0);

        // the first frame's go names engine 0, the second's engine 1 (the receiver's): the flags are shared
        t.sendSlot(n == 0 ? GO : GO_ENGINE1, "go");
        for (int64_t c = 0; c < FRAME_WAIT && t.line.frames.size() == before; c++) t.clocks(1);
        t.check("one frame on the line", t.line.frames.size(), before + 1);
        if (t.line.frames.size() != before + 1) break;
        const std::vector<uint8_t> &got = t.line.frames.back().nibbles;
        t.check("frame length in nibbles", got.size(), f.nibbles.size());
        size_t wrong = 0;
        for (size_t i = 0; i < got.size() && i < f.nibbles.size(); i++) {
            if (got[i] != f.nibbles[i] && wrong++ < 4) t.check(("nibble " + std::to_string(i)).c_str(), got[i], f.nibbles[i]);
        }
        t.check("wrong nibbles", wrong, 0);
        t.check("TX_EN low after the frame", t.dut.enableTX, 0);
        std::printf("frame %zu: %zu nibbles on the line as expected\n", n, got.size());

        // what came back through the receiver: the frame after the SFD
        std::vector<uint8_t> back;
        bool bad = false, ended = false;
        size_t words = 0;
        while (!ended && !t.gaveUp && words < 600) {
            const uint32_t word = t.nextWord();
            std::fprintf(rxFile, "%08x\n", word);
            words++;
            ended = wordNibbles(word, back, bad);
        }
        t.check("received frame ended", ended, 1);
        t.check("received words well formed", bad, 0);
        t.check("received nibbles", back.size(), f.nibbles.size() - ETH_START_NIBBLES);
        size_t wrongBack = 0;
        for (size_t i = 0; i < back.size() && i + ETH_START_NIBBLES < f.nibbles.size(); i++) {
            if (back[i] != f.nibbles[i + ETH_START_NIBBLES] && wrongBack++ < 4)
                t.check(("received nibble " + std::to_string(i)).c_str(), back[i], f.nibbles[i + ETH_START_NIBBLES]);
        }
        t.check("wrong received nibbles", wrongBack, 0);
        std::printf("frame %zu: %zu nibbles back through the receiver in %zu RX words\n", n, back.size(), words);
    }
    std::fclose(rxFile);

    t.clocks(1100000);                         // idle for more than one link pulse period (16 ms = 960000 chip clocks): the host link is fast now, the frames alone take less
    t.check("frames on the line", t.line.frames.size(), expected.size());
    for (const std::string &e : t.line.lineErrors) std::printf("line error: %s\n", e.c_str());
    t.check("line errors", t.line.lineErrors.size(), 0);
    t.check("clocks with both pads high", t.bothHigh, 0);
    t.check("link pulses seen while idle", t.line.pulses.empty(), 0);
    std::printf("MII: %d changes of TXD/TX_EN, the latest %d of PHY clocks after TX_CLK rose (at most %d)\n",
                t.miiChanges, t.maxDelay, MAX_MII_DELAY);
    t.check("MII changes too late after TX_CLK", t.lateChanges, 0);
    t.markConsumed();
    t.checkLinkQuiet();

    return t.finish("PASS: PioAsicEthernet testbench");
}
