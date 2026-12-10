// EthernetRX, the receive half of the 10BASE-T PHY, at 120 MHz, fed by a line model that is not tied to its clock:
// the output of the differential input buffer, changing at any time (picosecond resolution), from a partner whose
// clock is up to 200 ppm off ours (100 ppm each side) and whose edges jitter. An MII MAC model reads RXD and RX_DV at
// every rise of RX_CLK.
//   * frames: preamble, delimiter D5, data, start of idle; 64- and 1518-byte frames at 0 and +-200 ppm with +-12 ns
//     of jitter on every edge, a preamble cut to 24 bits (+-8 ns), a 10 ns glitch near a bit boundary, a frame
//     straight after line noise. Every byte after the delimiter must come out, in order, and nothing else
//   * squelch: link pulses, and line noise (fast: 2-40 ns between edges; slow: 50-150 ns, close to the bit rate) must
//     give no frame and no carrier
//   * MII timing: RX_CLK rises at least 40 clocks apart, high 20 clocks; RXD and RX_DV change only at a rise
// With +sweep it also prints how many of 10 long frames at +-200 ppm survive more jitter, from 8 to 20 ns (a report,
// not a check: IEEE 802.3 asks a receiver for 13.5 ns at the end of 100 m of cable). On 2026-12-10: all 10 up to
// +-14 ns, 6 at +-16, 2 at +-18, none at +-20.
//
// C++ testbench for Verilator (top level EthernetRX).
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

#include "ClockBench.h"
#include "VEthernetRX.h"

namespace {

constexpr double HALF_CLK_120MHZ_NS = 4.16667;
constexpr double BIT_NS             = 100.0;

struct Rng {
    uint32_t s;
    uint32_t next() {
        s = s * 1664525u + 1013904223u;
        return s >> 8;
    }
    double uniform(double lo, double hi) { return lo + (hi - lo) * (next() & 0xFFFFFF) / 16777216.0; }
};

// The line as a list of level changes, built in time order.
class Line {
public:
    struct Event {
        double ns;
        int    level;
    };
    std::vector<Event> events;
    double             now = 0;                   // the end of what is built so far
    int                level = 0;
    Rng                rng{777};

    void set(double ns, int l) {
        if (l == level) return;
        events.push_back({ns, l});
        level = l;
    }
    void idle(double ns) {
        set(now, 0);
        now += ns;
    }
    // the line at 0 V through a buffer with no threshold: it toggles at random
    void noise(double ns, double minGap, double maxGap) {
        double end = now + ns;
        for (double t = now + rng.uniform(minGap, maxGap); t < end; t += rng.uniform(minGap, maxGap)) set(t, !level);
        now = end;
        set(now, 0);
    }
    void linkPulse() {
        set(now, 1);
        set(now + 100, 0);
        now += 100;
    }
    // preamble bits (1010...), D5, the bytes; each edge moved by up to +-jitterNs; then the start of idle. With
    // glitchBit >= 0, a 10 ns pulse 8 ns into that bit (counted from the first preamble bit): after its boundary edge
    // (if it has one) by more than a sample, and over before the mid-bit window opens 25 ns into the bit
    void frame(const std::vector<uint8_t> &bytes, int preambleBits, double ppm, double jitterNs, int glitchBit = -1) {
        std::vector<int> bits;
        for (int i = 0; i < preambleBits; i++) bits.push_back(i % 2 == 0);
        for (int i = 0; i < 8; i++) bits.push_back((0xD5 >> i) & 1);
        for (uint8_t b : bytes)
            for (int i = 0; i < 8; i++) bits.push_back((b >> i) & 1);
        double half = BIT_NS / 2 * (1 + ppm * 1e-6);
        double t0 = now + 50;                     // a little idle first
        double lastEdge = t0;
        for (size_t k = 0; k < 2 * bits.size(); k++) {
            int b = bits[k / 2];
            int l = (k % 2) ? b : !b;             // first half the complement, second half the bit
            if (l != level) {
                lastEdge = t0 + k * half + rng.uniform(-jitterNs, jitterNs);
                set(lastEdge, l);
            }
            if (static_cast<int>(k) == 2 * glitchBit) {
                set(t0 + k * half + 8, !level);
                set(t0 + k * half + 18, !level);
            }
        }
        double end = t0 + 2 * bits.size() * half;
        // start of idle: high for 300 ns from the edge that starts it
        if (level == 0) {
            lastEdge = end;
            set(end, 1);
        }
        set(lastEdge + 300, 0);
        now = lastEdge + 300;
    }
};

std::vector<uint8_t> randomBytes(size_t n, uint32_t seed) {
    Rng r{seed};
    std::vector<uint8_t> v(n);
    for (auto &b : v) b = static_cast<uint8_t>(r.next());
    return v;
}

class Bench : public ClockBench<VEthernetRX> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_120MHZ_NS, 2e9) {
        dut.rstN   = 0;
        dut.lineRX = 0;
    }

    Line                              line;
    std::vector<std::vector<uint8_t>> received;
    int     carrierStarts = 0;
    int64_t clock = 0;
    int     timingErrors = 0, rises = 0;

    // run until the line model has played everything, and a little more
    void play() {
        while (nowNs() < line.now + 2000) clocks(1000);
    }

protected:
    void beforeRisingEdge() override {
        if (dut.carrier && !lastCarrier) carrierStarts++;
        lastCarrier = dut.carrier;

        bool rise = dut.clockRX && !lastClock;
        if (rise) {
            if (lastRise >= 0 && clock - lastRise < 40) timingErrors++;
            lastRise = clock;
            rises++;
            heldData  = dut.dataRX;
            heldValid = dut.validRX;
            if (dut.validRX) {
                nibbles.push_back(dut.dataRX);
            } else {
                std::vector<uint8_t> bytes;
                for (size_t i = 0; i + 1 < nibbles.size(); i += 2)
                    bytes.push_back(static_cast<uint8_t>(nibbles[i] | (nibbles[i + 1] << 4)));
                if (nibbles.size() % 2) bytes.push_back(0xEE);    // half a byte: never sent
                received.push_back(bytes);
                nibbles.clear();
            }
        } else if (lastRise >= 0 && (dut.dataRX != heldData || dut.validRX != heldValid)) {
            timingErrors++;                       // RXD or RX_DV changed between rises
        }
        if (lastRise >= 0 && clock - lastRise == 20 && dut.clockRX) timingErrors++;   // high 20 clocks
        if (lastRise >= 0 && clock - lastRise < 20 && !dut.clockRX) timingErrors++;
        lastClock = dut.clockRX;
    }

    void afterRisingEdge() override { clock++; }

    bool settle() override {
        bool changed = false;
        // the bench's time is in whole picoseconds: compare at that resolution, or an edge whose time has a
        // fraction of a picosecond misses its wake-up and waits for the next clock edge
        double now = nowNs() + 0.0005;
        while (next < line.events.size() && line.events[next].ns <= now) {
            changed |= drive(dut.lineRX, line.events[next].level);
            next++;
        }
        if (next < line.events.size() && line.events[next].ns != requested) {
            requested = line.events[next].ns;
            wakeAtNs(requested);
        }
        return changed;
    }

private:
    size_t               next = 0;
    double               requested = -1;
    bool                 lastCarrier = false, lastClock = false;
    int64_t              lastRise = -1;
    uint8_t              heldData = 0;
    bool                 heldValid = false;
    std::vector<uint8_t> nibbles;
};

}  // namespace

int main(int argc, char **argv) {
    bool sweep = false;
    for (int i = 1; i < argc; i++) sweep |= std::strcmp(argv[i], "+sweep") == 0;

    Bench t(argc, argv);
    t.clocks(10);
    t.dut.rstN = 1;

    std::vector<std::vector<uint8_t>> sent;
    auto send = [&](size_t n, uint32_t seed, int preamble, double ppm, double jitter) {
        sent.push_back(randomBytes(n, seed));
        t.line.frame(sent.back(), preamble, ppm, jitter);
        t.line.idle(9600);                        // the interframe gap
    };

    t.line.idle(2000);
    for (int i = 0; i < 3; i++) {
        t.line.linkPulse();
        t.line.idle(2000);
    }
    send(64, 1, 56, 0, 0);
    send(64, 2, 56, +200, 12);
    send(64, 3, 56, -200, 12);
    send(1518, 4, 56, +200, 12);
    send(1518, 5, 56, -200, 12);
    send(1518, 6, 24, -200, 8);                   // a preamble shortened by repeaters
    sent.push_back(randomBytes(64, 8));           // a glitch near a bit boundary in byte 20: ignored
    t.line.frame(sent.back(), 56, 0, 0, 56 + 8 + 20 * 8 + 3);
    t.line.idle(9600);
    t.line.noise(50000, 2, 40);                   // fast noise on an idle line
    t.line.noise(200000, 50, 150);                // slow noise, near the bit rate
    t.line.noise(3000, 2, 40);                    // and a frame straight after noise
    send(60, 7, 56, 0, 5);
    t.line.linkPulse();
    t.line.idle(2000);

    t.play();

    t.check("frames received", static_cast<uint32_t>(t.received.size()), static_cast<uint32_t>(sent.size()));
    t.check("carriers (one per frame: none from link pulses or noise)", static_cast<uint32_t>(t.carrierStarts),
            static_cast<uint32_t>(sent.size()));
    for (size_t i = 0; i < t.received.size() && i < sent.size(); i++) {
        const auto &got = t.received[i], &want = sent[i];
        t.check("frame length (bytes)", static_cast<uint32_t>(got.size()), static_cast<uint32_t>(want.size()));
        int wrong = 0;
        for (size_t k = 0; k < got.size() && k < want.size(); k++) wrong += got[k] != want[k];
        if (wrong) std::printf("frame %zu: %d wrong bytes\n", i, wrong);
        t.check("wrong bytes in frame", static_cast<uint32_t>(wrong), 0);
    }
    t.check("MII timing errors (RX_CLK spacing and high time, RXD/RX_DV between rises)",
            static_cast<uint32_t>(t.timingErrors), 0);

    if (sweep) {
        for (int jitter = 8; jitter <= 20; jitter += 2) {
            size_t before = t.received.size();
            t.line.idle(t.nowNs() + 1000 - t.line.now);   // play() ran past the end of the line: start after now
            std::vector<std::vector<uint8_t>> batch;
            for (int k = 0; k < 10; k++) {
                batch.push_back(randomBytes(1518, 100 + jitter * 10 + k));
                t.line.frame(batch.back(), 56, (k % 2) ? 200 : -200, jitter);
                t.line.idle(9600);
            }
            t.play();
            // a lost frame shifts the ones after it, so look for each one among all that came
            int good = 0;
            for (const auto &f : batch)
                for (size_t i = before; i < t.received.size(); i++)
                    if (t.received[i] == f) {
                        good++;
                        break;
                    }
            std::printf("jitter +-%d ns: %d of 10 frames of 1518 bytes received intact (%zu frames seen)\n", jitter,
                        good, t.received.size() - before);
        }
    }

    return t.finish("PASS: EthernetRX testbench");
}
