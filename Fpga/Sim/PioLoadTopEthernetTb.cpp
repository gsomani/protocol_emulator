// The board top level PioLoadTop with the 10BASE-T PHY at its own 120 MHz (EthernetPLL with SIM_CLOCK_120): load the
// transmit MAC (EthMacTX on engine 0) over the serial line, push the words of a frame, and check that nothing goes on
// the line until the go (a host-link frame that sets IRQ flag 0), and then exactly that frame: the frames of
// Tools/PioEthernet.py script (Build/Frames/Eth_*), a short one and a long one of two data frames that ends in the
// middle of a word. An independent decoder of the pads (ManchesterLineCheck.h) checks the line: every bit, the start
// of idle, link pulses in between, no line errors.
//
// The pair is looped back into the receiver (PioLoadTopEthernetDut), and the receive MAC (EthMacRX on engine 1) sends
// what the PHY passes on to the host: after each frame the bench reads its RX words, decodes them here (the format is in
// EthMacRX.pio) and checks they are the frame after the SFD, nibble for nibble, and nothing else. It writes every RX
// word to Build/EthernetRxWords.txt, from which Tools/PioEthernet.py decode finds the frames and checks their FCS.
//
// The MII timing between the two clock domains: the PHY takes TXD and TX_EN 47 of its 48 clocks after TX_CLK rises
// (through two flops). The bench measures, in 120 MHz clocks, how long after a rise of TX_CLK the top level's TXD and
// TX_EN change, and checks it is at most MAX_MII_DELAY (EthernetTXTb's MAC model changes them 1 to 40 clocks after).
//
// C++ testbench for Verilator (top level PioLoadTopEthernetDut).
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

#include "HostLink.h"
#include "ManchesterLineCheck.h"
#include "VPioLoadTopEthernetDut.h"

namespace {

constexpr int     MAX_MII_DELAY = 40;          // 120 MHz clocks from a TX_CLK rise to a change of TXD or TX_EN
constexpr int64_t FRAME_WAIT    = 400000;      // 27 MHz clocks to wait for a frame on the line after the go (15 ms)
constexpr size_t  START_NIBBLES = 16;          // preamble and SFD: what the receiver does not pass on

struct LineFrame {
    int                  dataFrames;           // data frames (Eth_<k>.hex) of its words
    std::vector<uint8_t> nibbles;              // on the line
};

class Bench : public HostLinkBench<VPioLoadTopEthernetDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, CLK_27MHZ_HALF_NS, 1e9, UART_BIT_NS, 3000000) {
        dut.keyRstN = 0;
    }

    ManchesterLineCheck line;
    int64_t clock120 = 0;                      // rising edges of the PHY's clock
    int64_t lastRiseTX = -1;                   // clock of the last TX_CLK rise
    int     maxDelay = 0, lateChanges = 0, miiChanges = 0, bothHigh = 0;

protected:
    bool settle() override {
        HostLinkBench::settle();
        if (dut.clock120 && !last120) sample120();
        last120 = dut.clock120;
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

std::vector<LineFrame> readExpected(const std::string &path) {
    std::vector<LineFrame> out;
    std::ifstream in(path);
    int chunks;
    std::string digits;
    while (in >> chunks >> digits) {
        LineFrame f{chunks, {}};
        for (char c : digits) f.nibbles.push_back(static_cast<uint8_t>(std::stoi(std::string(1, c), nullptr, 16)));
        out.push_back(f);
    }
    return out;
}

// one RX word of EthMacRX: its nibbles, and whether it ends a frame (bit 31 clear: the end sample at the top, then the
// frame's last nibbles going down while their RX_DV bit is set)
bool wordNibbles(uint32_t word, std::vector<uint8_t> &out, bool &bad) {
    if (word >> 31) {
        for (int j = 0; j < 6; j++) {
            const uint32_t sample = (word >> (2 + 5 * j)) & 0x1F;
            if (!(sample & 0x10)) bad = true;
            out.push_back(sample & 0xF);
        }
        return false;
    }
    std::vector<uint8_t> last;
    int m = 2;
    for (; m <= 6; m++) {
        const uint32_t sample = (word >> (32 - 5 * m)) & 0x1F;
        if (!(sample & 0x10)) break;
        last.push_back(sample & 0xF);
    }
    const int used = 5 * m - 5;                    // the end sample and the nibbles above
    if (used < 32 && (word & ((1u << (32 - used)) - 1)) != 0) bad = true;
    out.insert(out.end(), last.rbegin(), last.rend());
    return true;
}

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    const std::vector<LineFrame> expected = readExpected("Build/Frames/Eth_frames.txt");
    t.check("frames in Eth_frames.txt", expected.size(), 2);
    t.loadFrames({"EthMacTXLoad", "EthMacRXLoad", "Eth_go", "Eth_go1"});
    enum { LOAD_MAC, LOAD_RX, GO, GO_ENGINE1, FIRST_DATA };
    std::FILE *rxFile = std::fopen("Build/EthernetRxWords.txt", "w");
    if (!rxFile) {
        std::puts("FAIL: cannot write Build/EthernetRxWords.txt");
        return 1;
    }
    int dataFrames = 0;
    for (const LineFrame &f : expected) dataFrames += f.dataFrames;
    for (int k = 0; k < dataFrames; k++) t.readFrameFile(FIRST_DATA + k, "Build/Frames/Eth_" + std::to_string(k) + ".hex");

    t.clocks(5);
    t.dut.keyRstN = 1;
    t.clocks(40);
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
        t.check("received nibbles", back.size(), f.nibbles.size() - START_NIBBLES);
        size_t wrongBack = 0;
        for (size_t i = 0; i < back.size() && i + START_NIBBLES < f.nibbles.size(); i++) {
            if (back[i] != f.nibbles[i + START_NIBBLES] && wrongBack++ < 4)
                t.check(("received nibble " + std::to_string(i)).c_str(), back[i], f.nibbles[i + START_NIBBLES]);
        }
        t.check("wrong received nibbles", wrongBack, 0);
        std::printf("frame %zu: %zu nibbles back through the receiver in %zu RX words\n", n, back.size(), words);
    }
    std::fclose(rxFile);

    t.clocks(20000);
    t.check("frames on the line", t.line.frames.size(), expected.size());
    for (const std::string &e : t.line.lineErrors) std::printf("line error: %s\n", e.c_str());
    t.check("line errors", t.line.lineErrors.size(), 0);
    t.check("clocks with both pads high", t.bothHigh, 0);
    t.check("link pulses seen while idle", t.line.pulses.empty(), 0);
    std::printf("MII: %d changes of TXD/TX_EN, the latest %d of 120 MHz clocks after TX_CLK rose (at most %d)\n",
                t.miiChanges, t.maxDelay, MAX_MII_DELAY);
    t.check("MII changes too late after TX_CLK", t.lateChanges, 0);
    t.markConsumed();
    t.checkLinkQuiet();

    return t.finish("PASS: PioLoadTopEthernet testbench");
}
