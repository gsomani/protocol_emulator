// UsbHostNrzi (USB low-speed transmitter with NRZI and bit stuffing in the PIO program) through PioLoadCore at real timing (27 MHz clock,
// 115200 baud serial link, 1.5 Mbps bus). The program and the data frames come from Tools/PioLoad.py and Tools/PioUsbNrzi.py
// (Build/Frames/UsbHostNrziLoad.hex, UsbNrzi_<n>.hex, UsbNrzi_exp.txt): the host sends the bits of every packet as they are, one
// byte to a TX word, and the program has to put the NRZI-coded, bit-stuffed packet and its EOP on D+ and D-; a bus reset is a command word
// of its own (SE0 for the number of cycles in it).
// Built with USB_CRC defined (the Makefile's PioUsbCrcTb), the same checks run on the program that leaves the CRC16 to the engine's CRC
// unit (Build/Frames/UsbHostNrziCrcLoad.hex, UsbCrc_<n>.hex, UsbCrc_exp.txt).
//
// The bus is the one of UsbBench.h with no device on it (devOe = 0). The testbench records D+ and D- at every clock while the host drives
// and cuts the recording into one episode per command (the program releases the bus after every EOP and every reset). For every packet it checks:
//   * the first run is idle J, for the fixed idle time of the program (about 40 clocks);
//   * every other run is a whole number of bit times, 18 clocks each: so every pass through the loop took 18 clocks, with a bit
//     stuffed in or not, and the pins changed in the same cycle of every pass;
//   * the symbols, one per 18 clocks, are exactly PioUsb.encode(packet): SYNC, the NRZI-coded and stuffed PID, payload and CRC, the EOP
//     (SE0 SE0 J) and nothing else, including the packets whose last bit is a stuffed 0.
// For a bus reset: a short J, then SE0 for the cycles the command asked for (plus a few of the program's own), then one bit time of J (18 clocks).
// Then the bus must idle as J with the host not driving.
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "UsbBench.h"
#include "VPioLoadCoreDut.h"

namespace {

constexpr double BIT_TIME    = 18 * USB_CLK_DIV;   // clocks a bit: 18 at 27 MHz (1.5 Mbps); 19.97 on the ASIC
constexpr double EDGE_SLACK  = USB_CLK_DIV == 1.0 ? 0.0 : 1.0;   // the fractional divider moves an edge by up to a clock

// a run of `length` clocks as a whole number of bits, or -1 if it is not one
int wholeBits(int length) {
    const int bits = static_cast<int>(length / BIT_TIME + 0.5);
    return std::abs(length - bits * BIT_TIME) <= EDGE_SLACK ? bits : -1;
}
constexpr int    SYM_J = 2, SYM_K = 1, SYM_SE0 = 0;
#ifdef USB_CRC
const std::string FRAMES = FRAME_DIR "UsbCrc", LOAD_FRAME = FRAME_DIR "UsbHostNrziCrcLoad.hex";
constexpr const char *PASS_MESSAGE = "PASS: PioUsbCrc testbench";
#else
const std::string FRAMES = FRAME_DIR "UsbNrzi", LOAD_FRAME = FRAME_DIR "UsbHostNrziLoad.hex";
constexpr const char *PASS_MESSAGE = "PASS: PioUsbNrzi testbench";
#endif

class Bench : public UsbBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : UsbBench(argc, argv, 6000000, 4e9) {}

    // one entry per time the host drove the bus: its symbol (D+ in bit 0, D- in bit 1) at every clock
    std::vector<std::vector<uint8_t>> episodes;

protected:
    void beforeRisingEdge() override {
        if (hostDriving()) {
            current.push_back(static_cast<uint8_t>(dpLine() | (dmLine() << 1)));
        } else if (!current.empty()) {
            episodes.push_back(current);
            current.clear();
        }
        UsbBench::beforeRisingEdge();
    }

private:
    std::vector<uint8_t> current;
};

struct Expected {
    char        kind;         // 'P' a packet, 'R' a bus reset
    int         cycles;       // a reset: the clocks of SE0 it asked for
    std::string symbols;      // a packet: 2 = J, 1 = K, 0 = SE0
};

struct Run {
    int symbol;
    int length;
};

std::vector<Run> runsOf(const std::vector<uint8_t> &samples) {
    std::vector<Run> runs;
    for (uint8_t s : samples) {
        if (!runs.empty() && runs.back().symbol == s) runs.back().length++;
        else runs.push_back({s, 1});
    }
    return runs;
}

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    std::vector<Expected> expected;
    if (std::FILE *f = std::fopen((FRAMES + "_exp.txt").c_str(), "r")) {
        char kind;
        char text[1024];
        while (std::fscanf(f, " %c %1023s", &kind, text) == 2) {
            if (kind == 'R') expected.push_back({kind, std::atoi(text), ""});
            else expected.push_back({kind, 0, text});
        }
        std::fclose(f);
    }
    int frameCount = 0;
    if (std::FILE *f = std::fopen((FRAMES + "_frames.txt").c_str(), "r")) {
        if (std::fscanf(f, "%d", &frameCount) != 1) frameCount = 0;
        std::fclose(f);
    }
    t.readFrameFile(0, LOAD_FRAME);
    for (int i = 0; i < frameCount; i++) t.readFrameFile(i + 1, FRAMES + "_" + std::to_string(i) + ".hex");
    t.releaseReset();
    t.check("frames read", frameCount >= 1, 1);
    t.check("commands read", expected.size() > 20, 1);
    t.check("load frame", t.frames[0].size() > 40, 1);
    t.check("bus idles as J before the load: D+", t.dpLine(), 0);
    t.check("bus idles as J before the load: D-", t.dmLine(), 1);

    t.sendSlot(0, "load");
    t.check("run", t.dut.run, 1);
    t.clocks(50);
    t.check("host not driving after the load", t.hostDriving(), 0);
    t.check("episodes before the first frame", static_cast<int>(t.episodes.size()), 0);

    for (int i = 0; i < frameCount; i++) t.sendSlot(i + 1, "frame");
    for (int wait = 0; wait < 1500 && t.episodes.size() < expected.size(); wait++) t.clocks(2000);      // the resets alone take 650,000 clocks
    t.clocks(200);
    t.check("one episode per command", static_cast<int>(t.episodes.size()), static_cast<int>(expected.size()));

    int wrong = 0, notWholeBits = 0, firstRunWrong = 0, resetWrong = 0, resets = 0;
    int firstRunMin = 1 << 30, firstRunMax = -1, se0Min = 1 << 30, se0Max = -1;
    int bitsChecked = 0;
    for (size_t i = 0; i < t.episodes.size() && i < expected.size(); i++) {
        std::vector<Run> runs = runsOf(t.episodes[i]);
        const Expected &e     = expected[i];
        if (e.kind == 'R') {
            // J (the pins are driven before SE0), SE0 for the cycles asked for and a few more, J for one bit time
            resets++;
            bool ok = runs.size() == 3 && runs[0].symbol == SYM_J && runs[1].symbol == SYM_SE0 && runs[2].symbol == SYM_J && wholeBits(runs[2].length) == 1 &&
                      runs[1].length >= e.cycles * USB_CLK_DIV - EDGE_SLACK && runs[1].length <= (e.cycles + 8) * USB_CLK_DIV + EDGE_SLACK;
            if (runs.size() == 3) {
                if (runs[1].length - e.cycles < se0Min) se0Min = runs[1].length - e.cycles;
                if (runs[1].length - e.cycles > se0Max) se0Max = runs[1].length - e.cycles;
            }
            if (!ok) {
                resetWrong++;
                std::printf("  command %zu (a reset of %d clocks): %zu runs", i, e.cycles, runs.size());
                for (const Run &r : runs) std::printf(", symbol %d for %d", r.symbol, r.length);
                std::printf("\n");
            }
            continue;
        }
        bool ok = !runs.empty() && runs[0].symbol == SYM_J;
        if (ok) {
            if (runs[0].length < firstRunMin) firstRunMin = runs[0].length;
            if (runs[0].length > firstRunMax) firstRunMax = runs[0].length;
            if (runs[0].length < 30 * USB_CLK_DIV - EDGE_SLACK || runs[0].length > 50 * USB_CLK_DIV + EDGE_SLACK) {
                firstRunWrong++;
                ok = false;
            }
        } else {
            firstRunWrong++;
        }
        std::string got;
        for (size_t r = 1; r < runs.size(); r++) {
            const int bits = wholeBits(runs[r].length);
            if (bits < 0) {
                notWholeBits++;
                std::printf("  packet %zu: a run of symbol %d is %d clocks, not a whole number of %.3f-clock bits\n", i, runs[r].symbol, runs[r].length, BIT_TIME);
                ok = false;
            }
            got.append(static_cast<size_t>(bits < 0 ? 0 : bits), static_cast<char>('0' + runs[r].symbol));
        }
        bitsChecked += static_cast<int>(got.size());
        if (got != e.symbols) {
            ok = false;
            std::printf("  packet %zu: symbols differ\n    got  %s\n    want %s\n", i, got.c_str(), e.symbols.c_str());
        }
        if (!ok) wrong++;
    }
    std::printf("  %zu commands (%d resets), %d symbols checked; the idle J before a packet is %d to %d clocks; SE0 of a reset is %d to %d clocks longer than asked\n",
                t.episodes.size(), resets, bitsChecked, firstRunMin, firstRunMax, se0Min, se0Max);
    t.check("resets whose SE0 or J is not as asked", resetWrong, 0);
    t.check("runs that are not a whole number of bit times", notWholeBits, 0);
    t.check("packets whose idle J before them is not the fixed time", firstRunWrong, 0);
    t.check("packets whose symbols are not encode(packet)", wrong, 0);

    t.check("bus idles as J at the end: D+", t.dpLine(), 0);
    t.check("bus idles as J at the end: D-", t.dmLine(), 1);
    t.check("host not driving at the end", t.hostDriving(), 0);
    t.check("host and device never drove together", t.contention(), 0);
    t.check("uart errors", t.uartErrCount, 0);
    t.check("no unread acknowledgements", static_cast<int>(t.pendingAcks()), 0);

    return t.finish(PASS_MESSAGE);
}
