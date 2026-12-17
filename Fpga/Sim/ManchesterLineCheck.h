// An independent decoder of the 10BASE-T transmit pair, sampled once per 120 MHz clock (the line state the two pads
// drive: +1, -1 or 0 when idle). It splits the line into bursts of activity between idle stretches and classifies
// each one:
//   * a link pulse (NLP): one positive run of NLP_CLOCKS
//   * a frame: Manchester half-bits of HALF_CLOCKS (runs of one or two half-bits), each bit a (-,+) for a 1 or a
//     (+,-) for a 0, bit 0 of a nibble first, ended by the start of idle: a last positive run of IDLE_HIGH_CLOCKS
//     counted from the edge that starts it (after a final 1, that run includes the 1's second half)
// Anything else is a line error, with a message saying why.
#pragma once

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#ifndef PHY_MHZ
#define PHY_MHZ 120                                // the PHY's clock: 120, or 60 for the ASIC (6 clocks a bit)
#endif

class ManchesterLineCheck {
public:
    static constexpr int HALF_CLOCKS      = PHY_MHZ / 20;       // 50 ns (6 clocks at 120 MHz)
    static constexpr int NLP_CLOCKS       = PHY_MHZ / 10;       // 100 ns
    static constexpr int IDLE_HIGH_CLOCKS = PHY_MHZ * 3 / 10;   // 300 ns

    struct Frame {
        int64_t              startClock;           // first driven clock
        int64_t              endClock;             // first idle clock after the start of idle
        std::vector<uint8_t> nibbles;
    };

    std::vector<int64_t>     pulses;               // start clock of every link pulse
    std::vector<Frame>       frames;
    std::vector<std::string> lineErrors;

    // the line in clock n (called for every clock, in order)
    void sample(int64_t n, int level) {
        if (level == runLevel) return;
        if (runLevel != 0) burst.push_back({runLevel, runStart, n - runStart});
        if (level == 0) classifyBurst(n);
        runLevel = level;
        runStart = n;
    }

private:
    struct Run {
        int     level;
        int64_t start;
        int64_t length;
    };

    int              runLevel = 0;
    int64_t          runStart = 0;
    std::vector<Run> burst;                        // the runs since the line was last idle

    void error(const Run &at, const std::string &why) {
        char buf[200];
        std::snprintf(buf, sizeof buf, "clock %lld: %s", static_cast<long long>(at.start), why.c_str());
        lineErrors.push_back(buf);
    }

    void classifyBurst(int64_t idleStart) {
        std::vector<Run> runs;
        runs.swap(burst);
        const Run &first = runs.front();
        if (runs.size() == 1 && first.level > 0 && first.length == NLP_CLOCKS) {
            pulses.push_back(first.start);
            return;
        }
        const Run &last = runs.back();
        if (last.level < 0) {
            error(last, "a burst that ends negative (no start of idle)");
            return;
        }
        if (last.length != IDLE_HIGH_CLOCKS) {
            error(last, "last high of " + std::to_string(last.length) + " clocks, want " +
                            std::to_string(IDLE_HIGH_CLOCKS) + " (start of idle)");
            return;
        }
        // the half-bits before the last run: runs of one or two halves
        std::vector<int> halves;
        for (size_t i = 0; i + 1 < runs.size(); i++) {
            const Run &r = runs[i];
            if (r.length != HALF_CLOCKS && r.length != 2 * HALF_CLOCKS) {
                error(r, "a run of " + std::to_string(r.length) + " clocks inside a frame (want " + std::to_string(HALF_CLOCKS) + " or " + std::to_string(2 * HALF_CLOCKS) + ")");
                return;
            }
            for (int64_t k = 0; k < r.length / HALF_CLOCKS; k++) halves.push_back(r.level);
        }
        // an odd count: the second half of a final 1 is the beginning of the last run
        if (halves.size() % 2) halves.push_back(+1);
        if (halves.empty() || halves.size() % 8) {
            error(first, "a frame of " + std::to_string(halves.size() / 2) + " bits, not whole nibbles");
            return;
        }
        Frame f{first.start, idleStart, {}};
        for (size_t b = 0; b < halves.size() / 2; b++) {
            if (halves[2 * b] == halves[2 * b + 1]) {
                error(first, "no transition in the middle of bit " + std::to_string(b));
                return;
            }
            int bit = halves[2 * b + 1] > 0;       // (-,+) = 1, (+,-) = 0
            if (b % 4 == 0) f.nibbles.push_back(0);
            f.nibbles.back() |= static_cast<uint8_t>(bit << (b % 4));
        }
        frames.push_back(f);
    }
};
