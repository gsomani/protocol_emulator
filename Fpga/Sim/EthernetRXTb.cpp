// EthernetRX, the receive half of the 10BASE-T PHY, at 120 MHz, fed by a line model that is not tied to its clock:
// the two wires of the receive pair as two input pins read them, changing at any time (picosecond resolution), from a
// partner whose clock is up to 200 ppm off ours (100 ppm each side) and whose edges jitter. A transition moves the two
// wires up to 3 ns apart, in either order; an idle line reads both low, and line noise toggles each wire on its own.
// An MII MAC model reads RXD and RX_DV at every rise of RX_CLK.
//   * frames: preamble, delimiter D5, data, start of idle; 64- and 1518-byte frames at 0 and +-200 ppm with +-10 ns
//     of jitter on every edge (and the skew), a preamble cut to 24 bits (+-8 ns), a 10 ns glitch near a bit boundary,
//     a 10 ns glitch on one wire next to a mid-bit edge (the pair logic must ignore it), a frame straight after line
//     noise. Every byte after the delimiter must come out, in order, and nothing else
//   * squelch: link pulses, and line noise (fast: 2-40 ns between edges; slow: 50-150 ns, close to the bit rate) must
//     give no frame and no carrier
//   * MII timing: RX_CLK rises at least 40 clocks apart, high 20 clocks; RXD and RX_DV change only at a rise
// With +sweep it also prints how many of 10 long frames at +-200 ppm survive more jitter, from 8 to 20 ns (a report,
// not a check: IEEE 802.3 asks a receiver for 13.5 ns at the end of 100 m of cable). On 2026-12-11, with the
// 3 ns skew on top: all 10 up to +-12 ns, 9 at +-14, 4 at +-16, none at +-18.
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

#ifndef CLK_MHZ
#define CLK_MHZ 120                               // the PHY's clock: 120, or 60 for the ASIC (6 clocks a bit)
#endif
constexpr double HALF_CLK_120MHZ_NS = 500.0 / CLK_MHZ;
constexpr int    MII_MIN_PERIOD     = 40 * CLK_MHZ / 120;     // RX_CLK rises at least this many clocks apart
constexpr int    MII_HIGH           = 20 * CLK_MHZ / 120;     // and is high this many
constexpr double BIT_NS             = 100.0;

struct Rng {
    uint32_t s;
    uint32_t next() {
        s = s * 1664525u + 1013904223u;
        return s >> 8;
    }
    double uniform(double lo, double hi) { return lo + (hi - lo) * (next() & 0xFFFFFF) / 16777216.0; }
};

// The pair as a list of changes of the two wires (bit 0 = RD+, bit 1 = RD-), built in time order.
class Line {
public:
    static constexpr int    ONE  = 1;             // RD+ high, RD- low
    static constexpr int    ZERO = 2;             // RD+ low, RD- high
    static constexpr int    IDLE = 0;             // both at the bias: read as low
    static inline double SHIFT_NS = 0;        // rising edges this much earlier, falling ones later (a threshold off the bias)
    static inline double SKEW_NS = 3;               // how far apart the two wires of a transition cross the threshold
    struct Event {
        double ns;
        int    wires;
    };
    std::vector<Event> events;
    double             now = 0;                   // the end of what is built so far
    int                wires = IDLE;
    int                level = 0;                 // the last level driven (ONE or ZERO), as a bit
    Rng                rng{777};

    void setWires(double ns, int w) {
        if (w == wires) return;
        events.push_back({ns, w});
        wires = w;
    }
    // a transition to level l: one wire at ns, the other up to SKEW_NS later, either first
    void set(double ns, int l) {
        int target = l ? ONE : ZERO;
        level = l;
        ns += l ? -SHIFT_NS : SHIFT_NS;
        if (wires == target) return;
        int  changing = wires ^ target;
        double skew = rng.uniform(0, SKEW_NS);
        if (changing == 3) {
            int first = (rng.next() & 1) ? 1 : 2;
            setWires(ns, wires ^ first);
            setWires(ns + skew, target);
        } else {
            setWires(ns, target);
        }
    }
    void idle(double ns) {
        setWires(now, IDLE);
        now += ns;
    }
    // the line at the bias, near the inputs' threshold: each wire toggles at random on its own
    void noise(double ns, double minGap, double maxGap) {
        double end = now + ns;
        for (double t = now + rng.uniform(minGap, maxGap); t < end; t += rng.uniform(minGap, maxGap))
            setWires(t, wires ^ ((rng.next() & 1) ? 1 : 2));
        now = end;
        setWires(now, IDLE);
    }
    void linkPulse() {
        set(now, 1);
        setWires(now + 100, IDLE);
        now += 100;
    }
    // preamble bits (1010...), D5, the bytes; each edge moved by up to +-jitterNs; then the start of idle. With
    // glitchBit >= 0, a 10 ns pulse 8 ns into that bit (counted from the first preamble bit): after its boundary edge
    // (if it has one) by more than a sample, and over before the mid-bit window opens 25 ns into the bit
    // With wireGlitchBit >= 0, a 10 ns pulse on RD+ alone 10 ns after that bit's mid-bit edge: inside the window
    void frame(const std::vector<uint8_t> &bytes, int preambleBits, double ppm, double jitterNs, int glitchBit = -1,
               int wireGlitchBit = -1) {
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
            if (k == 0 || l != level) {           // from idle, the first half-bit is a change too
                lastEdge = t0 + k * half + rng.uniform(-jitterNs, jitterNs);
                set(lastEdge, l);
            }
            if (static_cast<int>(k) == 2 * glitchBit) {
                set(t0 + k * half + 8, !level);
                set(t0 + k * half + 18, !level);
            }
            if (static_cast<int>(k) == 2 * wireGlitchBit + 1) {
                setWires(t0 + k * half + 10, wires ^ 1);
                setWires(t0 + k * half + 20, wires ^ 1);
            }
        }
        double end = t0 + 2 * bits.size() * half;
        // start of idle: high for 300 ns from the edge that starts it
        if (level == 0) {
            lastEdge = end;
            set(end, 1);
        }
        setWires(lastEdge + 300, IDLE);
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
        dut.rstN    = 0;
        dut.plusRX  = 0;
        dut.minusRX = 0;
    }

    Line                              line;
    std::vector<std::vector<uint8_t>> received;
    int     carrierStarts = 0;
    int64_t clock = 0;
    int     timingErrors = 0, rises = 0;
    bool    debugCarrier = std::getenv("RX_DEBUG") != nullptr;     // RX_DEBUG=1: print when the carrier rises and falls

    // run until the line model has played everything, and a little more
    void play() {
        while (nowNs() < line.now + 2000) clocks(1000);
    }

protected:
    void beforeRisingEdge() override {
        if (dut.carrier && !lastCarrier) carrierStarts++;
        if (debugCarrier && !dut.carrier && lastCarrier) std::printf("  carrier fell at %.1f ns (%zu nibbles so far)\n", nowNs(), nibbles.size());
        if (debugCarrier && dut.carrier && !lastCarrier) std::printf("  carrier rose at %.1f ns\n", nowNs());
        lastCarrier = dut.carrier;

        bool rise = dut.clockRX && !lastClock;
        if (rise) {
            if (lastRise >= 0 && clock - lastRise < MII_MIN_PERIOD) timingErrors++;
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
        if (lastRise >= 0 && clock - lastRise == MII_HIGH && dut.clockRX) timingErrors++;   // high 20 clocks
        if (lastRise >= 0 && clock - lastRise < MII_HIGH && !dut.clockRX) timingErrors++;
        lastClock = dut.clockRX;
    }

    void afterRisingEdge() override { clock++; }

    bool settle() override {
        bool changed = false;
        // the bench's time is in whole picoseconds: compare at that resolution, or an edge whose time has a
        // fraction of a picosecond misses its wake-up and waits for the next clock edge
        double now = nowNs() + 0.0005;
        while (next < line.events.size() && line.events[next].ns <= now) {
            changed |= drive(dut.plusRX, line.events[next].wires & 1);
            changed |= drive(dut.minusRX, (line.events[next].wires >> 1) & 1);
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
    int  sweepFrom = 8, sweepTo = 20, sweepStep = 2;      // +sweepFrom=<ns> +sweepTo=<ns> +sweepStep=<ns>
    int  sweepPpm = 200, skewNs = 3, sweepLen = 1518, sweepOneSign = 0, shiftNs = 0;                      // +sweepPpm=<ppm> (alternating sign), +skew=<ns> between the wires
    for (int i = 1; i < argc; i++) {
        sweep |= std::strcmp(argv[i], "+sweep") == 0;
        std::sscanf(argv[i], "+sweepFrom=%d", &sweepFrom);
        std::sscanf(argv[i], "+sweepTo=%d", &sweepTo);
        std::sscanf(argv[i], "+sweepStep=%d", &sweepStep);
        std::sscanf(argv[i], "+sweepPpm=%d", &sweepPpm);
        std::sscanf(argv[i], "+skew=%d", &skewNs);
        std::sscanf(argv[i], "+len=%d", &sweepLen);
        std::sscanf(argv[i], "+shift=%d", &shiftNs);
        std::sscanf(argv[i], "+sweepOneSign=%d", &sweepOneSign);     // 1: every frame at +sweepPpm, not alternating
    }

    Line::SKEW_NS = skewNs;
    Line::SHIFT_NS = shiftNs;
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
    send(64, 2, 56, +200, 10);                    // +-10 ns of jitter and up to 3 ns of skew: 13 ns
    send(64, 3, 56, -200, 10);
    send(1518, 4, 56, +200, 10);
    send(1518, 5, 56, -200, 10);
    send(1518, 6, 24, -200, 8);                   // a preamble shortened by repeaters
    sent.push_back(randomBytes(64, 8));           // a glitch near a bit boundary in byte 20: ignored
    t.line.frame(sent.back(), 56, 0, 0, 56 + 8 + 20 * 8 + 3);
    t.line.idle(9600);
    sent.push_back(randomBytes(64, 9));           // a glitch on RD+ alone at a mid-bit edge in byte 30: ignored
    t.line.frame(sent.back(), 56, 0, 0, -1, 56 + 8 + 30 * 8 + 5);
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
        for (int jitter = sweepFrom; jitter <= sweepTo; jitter += sweepStep) {
            size_t before = t.received.size();
            t.line.idle(t.nowNs() + 1000 - t.line.now);   // play() ran past the end of the line: start after now
            std::vector<std::vector<uint8_t>> batch;
            for (int k = 0; k < 10; k++) {
                batch.push_back(randomBytes(sweepLen, 100 + jitter * 10 + k));
                t.line.frame(batch.back(), 56, (k % 2 || sweepOneSign) ? sweepPpm : -sweepPpm, jitter);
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
            if (std::getenv("RX_DEBUG") && t.received.size() > before) {
                const auto &f = t.received[before];
                size_t k = 0;
                while (k < f.size() && k < batch[0].size() && f[k] == batch[0][k]) k++;
                std::printf("  first frame seen: %zu bytes (sent %zu), first wrong byte at %zu\n", f.size(), batch[0].size(), k);
            }
            std::printf("jitter +-%d ns: %d of 10 frames of 1518 bytes received intact (%zu frames seen)\n", jitter,
                        good, t.received.size() - before);
        }
    }

    return t.finish("PASS: EthernetRX testbench");
}
