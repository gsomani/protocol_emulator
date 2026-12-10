// EthernetTX, the transmit half of the 10BASE-T PHY, at 120 MHz: an MII MAC model sends nibbles, and an independent
// decoder of the pads (ManchesterLineCheck.h) checks the line:
//   * link pulses: 12 clocks (100 ns) positive, exactly 1,920,000 clocks (16 ms) apart while idle, the first one
//     16 ms (less the pulse) after reset and after every frame; none during a frame
//   * frames: every bit 12 clocks with its transition in the middle, the nibbles exactly those the MAC sent, and the
//     start of idle a 36-clock (300 ns) high; frames that end in a 0 and in a 1, a lone nibble, the longest frame,
//     frames one nibble period apart
//   * the pads: never both high; TX_CLK 48 clocks a period, high for 24
// The MAC changes TXD and TX_EN between 1 and 40 clocks after it sees TX_CLK rise (pseudo-random), as the PIO engine
// in the 27 MHz domain would.
//
// C++ testbench for Verilator (top level EthernetTX).
#include <cstdint>
#include <cstdio>
#include <deque>
#include <vector>

#include "ClockBench.h"
#include "ManchesterLineCheck.h"
#include "VEthernetTX.h"

namespace {

constexpr double  HALF_CLK_120MHZ_NS = 4.16667;
constexpr double  TIMEOUT_NS         = 200e6;
constexpr int64_t NLP_PERIOD         = 1920000;   // clocks: 16 ms
constexpr int64_t NIBBLE_CLOCKS      = 48;

struct TxFrame {
    std::vector<uint8_t> nibbles;
    int                  gapAfter;                // idle nibble periods after it
};

class Bench : public ClockBench<VEthernetTX> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_120MHZ_NS, TIMEOUT_NS) {
        dut.rstN     = 0;
        dut.enableTX = 0;
        dut.dataTX   = 0;
    }

    ManchesterLineCheck line;
    std::deque<TxFrame> queue;                    // what the MAC still has to send
    std::vector<std::vector<uint8_t>> sent;       // every frame it started, in order
    int64_t clock = 0;                            // rising edges since the start
    int64_t resetReleased = 0;
    int     bothHigh = 0, clockErrors = 0, clockPeriods = 0;

    bool macIdle() const { return queue.empty() && !inFrame && gapLeft == 0 && pending < 0; }

protected:
    void beforeRisingEdge() override {
        int level = dut.plusTD ? (dut.minusTD ? 2 : +1) : (dut.minusTD ? -1 : 0);
        if (level == 2) {
            bothHigh++;
            level = 0;
        }
        line.sample(clock, level);

        // TX_CLK: rises every 48 clocks and is high for 24 of them (checked from the first whole period after
        // reset: reset holds it high)
        bool measured = dut.rstN && lastRise > resetReleased;
        if (dut.clockTX && !lastClockTX) {
            if (measured && clock - lastRise != NIBBLE_CLOCKS) clockErrors++;
            if (measured) clockPeriods++;
            lastRise = clock;
            // the MAC reacts some clocks later (its own synchroniser and program)
            pending = 1 + static_cast<int>(rng() % 40);
        }
        if (dut.clockTX) highCount++;
        if (!dut.clockTX && lastClockTX) {
            if (measured && highCount != NIBBLE_CLOCKS / 2) clockErrors++;
            highCount = 0;
        }
        lastClockTX = dut.clockTX;
    }

    void afterRisingEdge() override {
        clock++;
        if (pending > 0 && --pending == 0) {
            pending = -1;
            macStep();
        }
    }

private:
    bool     lastClockTX = false;
    int64_t  lastRise = -1;
    int      highCount = 0;
    int      pending = -1;                        // clocks until the MAC acts on the last TX_CLK rise
    bool     inFrame = false;
    size_t   index = 0;
    int      gapLeft = 0;
    uint32_t seed = 12345;

    uint32_t rng() {
        seed = seed * 1103515245u + 12345u;
        return seed >> 8;
    }

    // one TX_CLK period of the MAC: the next nibble, the end of a frame, or a gap
    void macStep() {
        if (inFrame) {
            const TxFrame &f = queue.front();
            if (index < f.nibbles.size()) {
                dut.dataTX = f.nibbles[index++];
                return;
            }
            inFrame = false;
            dut.enableTX = 0;
            dut.dataTX = static_cast<uint8_t>(rng() & 15);   // TXD is don't-care while TX_EN is low
            gapLeft = f.gapAfter;
            queue.pop_front();
            return;
        }
        if (gapLeft > 0) {
            gapLeft--;
            return;
        }
        if (!queue.empty()) {
            inFrame = true;
            index = 0;
            sent.push_back(queue.front().nibbles);
            dut.enableTX = 1;
            dut.dataTX = queue.front().nibbles[index++];
        }
    }
};

std::vector<uint8_t> nibblesOf(const std::vector<uint8_t> &bytes) {
    std::vector<uint8_t> n;
    for (uint8_t b : bytes) {
        n.push_back(b & 15);                      // the low nibble goes first
        n.push_back(b >> 4);
    }
    return n;
}

// preamble and start delimiter, then the bytes
std::vector<uint8_t> ethernetFrame(size_t length, uint32_t seed, uint8_t lastByte) {
    std::vector<uint8_t> bytes(7, 0x55);
    bytes.push_back(0xD5);
    for (size_t i = 0; i + 1 < length; i++) {
        seed = seed * 1664525u + 1013904223u;
        bytes.push_back(static_cast<uint8_t>(seed >> 24));
    }
    bytes.push_back(lastByte);
    return nibblesOf(bytes);
}

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(10);
    t.dut.rstN = 1;
    t.resetReleased = t.clock;

    // idle: three link pulses
    t.clocks(static_cast<int>(3 * NLP_PERIOD + 100));
    t.check("link pulses while idle", static_cast<uint32_t>(t.line.pulses.size()), 3);
    for (size_t i = 0; i < t.line.pulses.size(); i++) {
        int64_t want = t.resetReleased + (static_cast<int64_t>(i) + 1) * NLP_PERIOD - 12;
        // the pulse leaves the output flops a clock after the timer reaches it, and the reset takes a clock
        t.check("link pulse time (clocks after reset, less the expected)",
                static_cast<uint32_t>(t.line.pulses[i] - want), 1);
    }
    t.check("no frame while idle", static_cast<uint32_t>(t.line.frames.size()), 0);

    // frames
    t.queue.push_back({ethernetFrame(60, 1, 0x80), 20});     // ends in a 1 (bit 7 of the last byte)
    t.queue.push_back({ethernetFrame(60, 2, 0x7F), 1});      // ends in a 0, the next one a single period later
    t.queue.push_back({{0xF}, 1});                            // one nibble: 1111
    t.queue.push_back({{0x0}, 1});                            // 0000
    t.queue.push_back({{0x5, 0xA}, 3});
    t.queue.push_back({ethernetFrame(1518, 3, 0xC3), 24});   // the longest frame (with its FCS), 1526 bytes
    const size_t frameCount = t.queue.size();
    while (!t.macIdle()) t.clocks(1000);
    t.clocks(1000);
    int64_t lastEnd = t.line.frames.empty() ? 0 : t.line.frames.back().endClock;

    // then idle again: the next pulse 16 ms after the line went idle
    size_t pulsesBefore = t.line.pulses.size();
    t.clocks(static_cast<int>(NLP_PERIOD + 100));

    t.check("frames on the line", static_cast<uint32_t>(t.line.frames.size()), static_cast<uint32_t>(frameCount));
    for (size_t i = 0; i < t.line.frames.size() && i < t.sent.size(); i++) {
        const auto &got = t.line.frames[i].nibbles, &want = t.sent[i];
        t.check("frame length (nibbles)", static_cast<uint32_t>(got.size()), static_cast<uint32_t>(want.size()));
        int wrong = 0;
        for (size_t k = 0; k < got.size() && k < want.size(); k++) wrong += got[k] != want[k];
        t.check("wrong nibbles in frame", static_cast<uint32_t>(wrong), 0);
    }
    for (size_t i = 1; i < t.line.frames.size(); i++) {
        // a frame starts on a nibble boundary: whole periods after the previous one
        int64_t d = t.line.frames[i].startClock - t.line.frames[i - 1].startClock;
        t.check("frames start on nibble periods", static_cast<uint32_t>(d % NIBBLE_CLOCKS), 0);
    }
    t.check("one link pulse after the frames", static_cast<uint32_t>(t.line.pulses.size() - pulsesBefore), 1);
    if (t.line.pulses.size() > pulsesBefore)
        t.check("link pulse after the last frame (clocks after the line went idle)",
                static_cast<uint32_t>(t.line.pulses[pulsesBefore] - lastEnd), static_cast<uint32_t>(NLP_PERIOD - 12));
    for (int64_t p : t.line.pulses)
        for (const auto &f : t.line.frames)
            if (p >= f.startClock && p < f.endClock) t.check("link pulse inside a frame", 1, 0);

    for (const auto &e : t.line.lineErrors) std::printf("line error: %s\n", e.c_str());
    t.check("line errors", static_cast<uint32_t>(t.line.lineErrors.size()), 0);
    t.check("clocks with both pads high", static_cast<uint32_t>(t.bothHigh), 0);
    t.check("TX_CLK period or duty errors", static_cast<uint32_t>(t.clockErrors), 0);
    t.check("TX_CLK periods measured", t.clockPeriods > 100000, 1);

    return t.finish("PASS: EthernetTX testbench");
}
