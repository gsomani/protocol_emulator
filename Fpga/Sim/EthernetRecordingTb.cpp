// Our 10BASE-T PHY (EthernetRX, EthernetTX) against recordings of a real line: the Dock's RTL8201F sending, and other
// stations' frames arriving through the router, recorded on the board at 120 MHz by EthRecorder
// (Fpga/Ethernet/Recordings). A manifest (EthRecorder.py manifest) gives each recording's path, the pair its frame is
// on and the frame itself, from the RMII.
//
// Receive (clock recovery). Each recording's pair goes into EthernetRX's two input pins, and the MII must give exactly
// its frame, once (one carrier; a link pulse in a recording gives none):
//   * as recorded: the whole recording, a sample a clock, every change where the recorder saw it
//   * moved off the samples and stretched: around the frame, every edge at a random point of the 8.3 ns sample it
//     was seen in (where it really came is not known closer than that), the whole at a random phase of our clock,
//     and the time scaled by -200 to +200 ppm on top of the recording's own clock offset (two stations 100 ppm each
//     side; the recordings are -25 to 0 ppm), 3 seeds each
//   * margins, at +-200 ppm, 3 seeds each: +-8 ns of jitter on every edge (the same for the two wires of a
//     transition), and the wires' highs 10 ns longer or shorter each side (the input threshold further below or
//     above the bias: rising edges earlier and falling ones later by the shift, or the other way)
// With +sweep it also reports (no check) how many plays come through as the jitter and the shift grow. On 2026-12-12:
// all to +-10 ns of jitter, 44 of 54 at +-12, 27 at +-14; highs -15 to +10 ns each side (the lows of the recordings
// are already 42 ns, so at +15 the shorter ones fall under a sample and are missed).
//
// Transmit (Manchester encoding). For each recording of the RTL8201F sending, EthernetTX sends the same frame
// (preamble, SFD, frame, from an MII MAC model), and its pads are written as a recording of the TX pair
// (Build/EthernetRecording/<name>Ours.txt) for EthRecorder.py compare, which checks them against the RTL8201F's.
//
// C++ testbench for Verilator (top level EthernetRecordingDut).
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "ClockBench.h"
#include "VEthernetRecordingDut.h"

namespace {

#ifndef PHY_MHZ
#define PHY_MHZ 120                               // our clock: 120, or 60 for the ASIC's PHY (6 clocks a bit)
#endif
constexpr double HALF_CLK_NS        = 500.0 / PHY_MHZ;
// the recordings are of 120 MHz samples whatever our clock is
constexpr double CLOCK_NS           = 1000.0 / 120;
constexpr int    PRE_CLOCKS         = 2400;       // 20 us of the recording before its trigger, around the frame
constexpr int    POST_CLOCKS        = 6000;       // and 50 us after the frame
constexpr int    PAIR_CLOCKS        = 3;          // edges of the two wires this close are one transition
constexpr int    SEEDS              = 3;

struct Rng {
    uint32_t s;
    uint32_t next() {
        s = s * 1664525u + 1013904223u;
        return s >> 8;
    }
    double uniform(double lo, double hi) { return lo + (hi - lo) * (next() & 0xFFFFFF) / 16777216.0; }
};

// A recording (EthRecorder.sv's stream, as EthRecorder.py saves it), reduced to one pair: the two wires' values at
// the start and the clocks at which each changes.
struct Recording {
    std::string          path, name, pair;
    std::vector<uint8_t> frame;
    int64_t              clocks = 0, triggerClock = 0;
    int                  firstValue[2] = {0, 0};  // [0] = plus, [1] = minus
    std::vector<int64_t> changes[2];

    int valueAt(int wire, int64_t clock) const {
        int64_t n = std::upper_bound(changes[wire].begin(), changes[wire].end(), clock) - changes[wire].begin();
        return firstValue[wire] ^ static_cast<int>(n & 1);
    }
};

std::vector<uint8_t> hexBytes(const std::string &hex) {
    std::vector<uint8_t> out;
    for (size_t i = 0; i + 1 < hex.size(); i += 2) out.push_back(static_cast<uint8_t>(std::stoul(hex.substr(i, 2), nullptr, 16)));
    return out;
}

bool loadRecording(Recording &r) {
    std::ifstream in(r.path);
    if (!in) return false;
    std::vector<uint8_t> data;
    std::string          word;
    while (in >> word) {
        uint32_t w = static_cast<uint32_t>(std::stoul(word, nullptr, 16));
        for (int k = 0; k < 4; k++) data.push_back(static_cast<uint8_t>(w >> (8 * k)));
    }
    if (data.size() < 8 || (data[0] | data[1] << 8) != 0x5245) return false;
    int count = data[2] | data[3] << 8, trigger = data[4] | data[5] << 8;
    if (data.size() < 8 + 2 * static_cast<size_t>(count)) return false;
    int plusBit = r.pair == "tx" ? 9 : 7, minusBit = r.pair == "tx" ? 8 : 6;     // EthRecorder.py SIGNALS
    int last[2] = {-1, -1};
    for (int n = 0; n < count; n++) {
        int word16 = data[8 + 2 * n] | data[9 + 2 * n] << 8;
        int value = word16 >> 6, run = word16 & 0x3F;
        if (n == trigger) r.triggerClock = r.clocks;
        int bits[2] = {(value >> plusBit) & 1, (value >> minusBit) & 1};
        for (int w = 0; w < 2; w++) {
            if (last[w] < 0) r.firstValue[w] = bits[w];
            else if (bits[w] != last[w]) r.changes[w].push_back(r.clocks);
            last[w] = bits[w];
        }
        r.clocks += run;
    }
    return true;
}

std::vector<Recording> loadManifest(const char *path) {
    std::vector<Recording> list;
    std::ifstream          in(path);
    std::string            line;
    while (std::getline(in, line)) {
        std::istringstream fields(line);
        Recording          r;
        std::string        hex;
        if (!(fields >> r.path >> r.pair >> hex)) continue;
        r.frame = hexBytes(hex);
        size_t slash = r.path.find_last_of('/'), dot = r.path.find_last_of('.');
        r.name = r.path.substr(slash + 1, dot - slash - 1);
        if (!loadRecording(r)) {
            std::printf("FAIL cannot read the recording %s\n", r.path.c_str());
            std::exit(1);
        }
        list.push_back(r);
    }
    return list;
}

// How a recording is played: as recorded (a sample a clock), or moved off the samples with these changes.
struct Play {
    bool     asRecorded = false;
    double   ppm = 0;                             // added clock offset
    double   jitterNs = 0;                        // each transition moved up to this much either way
    double   highShiftNs = 0;                     // rising edges this much earlier, falling ones later
    uint32_t seed = 1;
};

struct Event {
    double ns;
    int    wire, value;
};

// The changes of the two wires, in time order, from `startNs` (a rising edge of our clock).
std::vector<Event> lineEvents(const Recording &r, const Play &p, double startNs, int64_t &fromClock, int64_t &toClock) {
    fromClock = p.asRecorded ? 0 : std::max<int64_t>(0, r.triggerClock - PRE_CLOCKS);
    toClock   = p.asRecorded ? r.clocks
                             : std::min<int64_t>(r.clocks, r.triggerClock + static_cast<int64_t>(r.frame.size() + 8) * 96 +
                                                               20 * 12 + POST_CLOCKS);
    Rng    rng{p.seed * 2654435761u + 12345};
    double phase = p.asRecorded ? CLOCK_NS / 2 : rng.uniform(0, CLOCK_NS);
    double scale = 1 + p.ppm * 1e-6;

    // the edges in recorded order, both wires, with where each goes
    struct Edge {
        int64_t clock;
        int     wire, rising;
        double  ns;
    };
    std::vector<Edge> edges;
    for (int w = 0; w < 2; w++)
        for (int64_t c : r.changes[w])
            if (c > fromClock && c < toClock) edges.push_back({c, w, r.valueAt(w, c), 0});
    std::sort(edges.begin(), edges.end(), [](const Edge &a, const Edge &b) { return a.clock < b.clock; });
    double jitter = 0;
    for (size_t i = 0; i < edges.size(); i++) {
        Edge  &e = edges[i];
        double t = static_cast<double>(e.clock - fromClock);
        if (!p.asRecorded) {
            t -= rng.uniform(0, 1);                                         // somewhere in the sample before
            bool paired = i > 0 && edges[i - 1].wire != e.wire && e.clock - edges[i - 1].clock <= PAIR_CLOCKS;
            if (!paired) jitter = rng.uniform(-p.jitterNs, p.jitterNs);     // a transition's wires move together
        }
        e.ns = startNs + phase + t * CLOCK_NS * scale + jitter + (e.rising ? -p.highShiftNs : p.highShiftNs);
    }
    // each wire in its own order: two edges that crossed (a pulse shifted out of existence) both go
    std::vector<Event> out;
    for (int w = 0; w < 2; w++) {
        std::vector<Event> wire;
        for (const Edge &e : edges) {
            if (e.wire != w) continue;
            if (!wire.empty() && e.ns <= wire.back().ns + 0.01) wire.pop_back();
            else wire.push_back({e.ns, w, e.rising});
        }
        out.insert(out.end(), wire.begin(), wire.end());
    }
    std::sort(out.begin(), out.end(), [](const Event &a, const Event &b) { return a.ns < b.ns; });
    return out;
}

class Bench : public ClockBench<VEthernetRecordingDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, 60e9) {
        dut.rstN     = 0;
        dut.plusRX   = 1;
        dut.minusRX  = 1;
        dut.enableTX = 0;
        dut.dataTX   = 0;
    }

    // receive: play the events, then a little more; the frames and carrier starts it gave
    std::vector<std::vector<uint8_t>> received;
    int                               carrierStarts = 0;

    void playLine(std::vector<Event> list, double endNs) {
        events = std::move(list);
        next = 0;
        requested = -1;
        settleNow();
        while (nowNs() < endNs) clocks(1000);
    }

    // transmit: the nibbles to send, and the pads (and TX_EN) a sample a clock while recording
    std::vector<uint8_t> txNibbles;
    size_t               txIndex = 0;
    bool                 txRecording = false;
    std::vector<int>     txSamples;               // EthRecorder sample bits: TX+ 9, TX- 8, TX_EN 5

protected:
    void beforeRisingEdge() override {
        if (dut.carrier && !lastCarrier) carrierStarts++;
        lastCarrier = dut.carrier;
        if (dut.clockRX && !lastClockRX) {
            if (dut.validRX) {
                nibbles.push_back(dut.dataRX);
            } else {
                std::vector<uint8_t> bytes;
                for (size_t i = 0; i + 1 < nibbles.size(); i += 2)
                    bytes.push_back(static_cast<uint8_t>(nibbles[i] | (nibbles[i + 1] << 4)));
                received.push_back(bytes);
                nibbles.clear();
            }
        }
        lastClockRX = dut.clockRX;
        // the file is of 120 MHz samples whatever our clock is: at 60 MHz each pad sample counts twice
        if (txRecording)
            for (int k = 0; k < 120 / PHY_MHZ; k++) txSamples.push_back(dut.plusTD << 9 | dut.minusTD << 8 | dut.enableTX << 5);
    }

    void afterRisingEdge() override {
        // the MAC: a new nibble (or the end) a few clocks after TX_CLK rises
        if (dut.clockTX && !lastClockTX) txWait = 5;
        lastClockTX = dut.clockTX;
        if (txWait > 0 && --txWait == 0) {
            if (txIndex < txNibbles.size()) {
                dut.enableTX = 1;
                dut.dataTX   = txNibbles[txIndex++];
            } else {
                dut.enableTX = 0;
            }
        }
    }

    bool settle() override {
        bool   changed = false;
        double now = nowNs() + 0.0005;
        while (next < events.size() && events[next].ns <= now) {
            if (events[next].wire == 0) changed |= drive(dut.plusRX, events[next].value);
            else changed |= drive(dut.minusRX, events[next].value);
            next++;
        }
        if (next < events.size() && events[next].ns != requested) {
            requested = events[next].ns;
            wakeAtNs(requested);
        }
        return changed;
    }

private:
    void settleNow() {
        if (!events.empty()) {
            requested = events[0].ns;
            wakeAtNs(requested);
        }
    }

    std::vector<Event>   events;
    size_t               next = 0;
    double               requested = -1;
    bool                 lastCarrier = false, lastClockRX = false, lastClockTX = false;
    int                  txWait = 0;
    std::vector<uint8_t> nibbles;
};

std::string hexOf(const std::vector<uint8_t> &v, size_t n) {
    std::string s;
    char        b[3];
    for (size_t i = 0; i < v.size() && i < n; i++) {
        std::snprintf(b, sizeof b, "%02x", v[i]);
        s += b;
    }
    return s;
}

// one play of a recording into the receiver: true when exactly its frame came out, once
bool receiveOnce(Bench &t, const Recording &r, const Play &p, bool report) {
    // the wires as the recording has them where this play starts, for a while first
    int64_t from = 0, to = 0;
    double  start = t.nowNs() + 2000;
    std::vector<Event> list = lineEvents(r, p, start, from, to);
    list.insert(list.begin(), {{t.nowNs() + 1, 0, r.valueAt(0, from)}, {t.nowNs() + 1, 1, r.valueAt(1, from)}});
    size_t framesBefore = t.received.size();
    int    carriersBefore = t.carrierStarts;
    double end = start + (to - from) * CLOCK_NS * (1 + p.ppm * 1e-6) + 2000;
    t.playLine(list, end);
    std::vector<std::vector<uint8_t>> got(t.received.begin() + static_cast<long>(framesBefore), t.received.end());
    int  carriers = t.carrierStarts - carriersBefore;
    bool ok = got.size() == 1 && got[0] == r.frame && carriers == 1;
    if (!ok && report) {
        std::printf("FAIL %s %s ppm %+.0f seed %u: %zu frame(s), %d carrier(s)", r.name.c_str(),
                    p.asRecorded ? "as recorded" : "moved", p.ppm, p.seed, got.size(), carriers);
        for (auto &f : got) std::printf("; %zu bytes %s%s", f.size(), hexOf(f, 16).c_str(), f == r.frame ? " (the frame)" : "");
        std::printf("\n");
    }
    return ok;
}

// our transmitter sends a recording's frame; its pads go to a file in EthRecorder's format
[[maybe_unused]] void transmit(Bench &t, const Recording &r, const std::string &outPath) {
    t.txNibbles.clear();
    for (int i = 0; i < 15; i++) t.txNibbles.push_back(0x5);
    t.txNibbles.push_back(0xD);
    for (uint8_t b : r.frame) {
        t.txNibbles.push_back(b & 0xF);
        t.txNibbles.push_back(b >> 4);
    }
    t.txIndex = 0;
    t.txSamples.clear();
    t.txRecording = true;
    while (t.txIndex < t.txNibbles.size() || t.dut.enableTX) t.clocks(100);
    while (t.dut.busyTX) t.clocks(100);
    t.clocks(1200);                               // 10 us of idle
    t.txRecording = false;

    // run-length words {sample, run}, as EthRecorder writes them; the trigger at TX_EN's rise
    std::vector<uint16_t> words;
    int                   trigger = 0;
    size_t                i = 0;
    while (i < t.txSamples.size()) {
        int    value = t.txSamples[i];
        size_t run = 1;
        while (i + run < t.txSamples.size() && t.txSamples[i + run] == value && run < 63) run++;
        if (trigger == 0 && (value & 0x20) && (i == 0 || !(t.txSamples[i - 1] & 0x20))) trigger = static_cast<int>(words.size());
        words.push_back(static_cast<uint16_t>(value << 6 | run));
        i += run;
    }
    std::vector<uint8_t> data = {0x45, 0x52, static_cast<uint8_t>(words.size()), static_cast<uint8_t>(words.size() >> 8),
                                 static_cast<uint8_t>(trigger), static_cast<uint8_t>(trigger >> 8), 15, 2};
    for (uint16_t w : words) {
        data.push_back(static_cast<uint8_t>(w));
        data.push_back(static_cast<uint8_t>(w >> 8));
    }
    while (data.size() % 4) data.push_back(0);
    FILE *f = std::fopen(outPath.c_str(), "w");
    if (!f) {
        std::printf("FAIL cannot write %s\n", outPath.c_str());
        std::exit(1);
    }
    for (size_t k = 0; k < data.size(); k += 4)
        std::fprintf(f, "%02x%02x%02x%02x\n", data[k + 3], data[k + 2], data[k + 1], data[k]);
    std::fclose(f);
}

}  // namespace

int main(int argc, char **argv) {
    const char *manifest = "Build/EthernetRecording/Manifest.txt";
    std::string outDir = "Build/EthernetRecording";
    bool        sweep = false;
    for (int i = 1; i < argc; i++) {
        if (std::strcmp(argv[i], "+sweep") == 0) sweep = true;
        if (std::strncmp(argv[i], "+manifest=", 10) == 0) manifest = argv[i] + 10;
        if (std::strncmp(argv[i], "+outdir=", 8) == 0) outDir = argv[i] + 8;     // for the transmitter's pad files (Ours.txt)
    }
    std::vector<Recording> recordings = loadManifest(manifest);
    if (recordings.empty()) {
        std::printf("FAIL no recordings in %s (make it with EthRecorder.py manifest)\n", manifest);
        return 1;
    }

    Bench t(argc, argv);
    t.clocks(10);
    t.dut.rstN = 1;
    t.clocks(10);

    // transmit first: within 16 ms of reset and of each other, before a link pulse comes
    int sent = 0;
#ifndef RX_ONLY                                   // (a receive-only build)
    for (const Recording &r : recordings) {
        if (r.pair != "tx") continue;
        transmit(t, r, outDir + "/" + r.name + "Ours.txt");
        sent++;
    }
    std::printf("transmit: %d frame(s) written for EthRecorder.py compare\n", sent);
#endif
    (void)outDir;
    (void)sent;

    // receive, as recorded and moved off the samples
    const double ppms[] = {-200, -100, 0, 100, 200};
    for (const Recording &r : recordings) {
        int passed = 0, tried = 0;
        Play p;
        p.asRecorded = true;
        tried++;
        passed += receiveOnce(t, r, p, true);
        for (double ppm : ppms)
            for (uint32_t seed = 1; seed <= SEEDS; seed++) {
                Play q;
                q.ppm = ppm;
                q.seed = seed;
                tried++;
                passed += receiveOnce(t, r, q, true);
            }
        t.check((r.name + " plays received").c_str(), static_cast<uint32_t>(passed), static_cast<uint32_t>(tried));
        std::printf("receive %s (%s, %zu bytes): %d of %d plays gave the frame\n", r.name.c_str(), r.pair.c_str(),
                    r.frame.size(), passed, tried);
    }

    // plays at +-200 ppm, SEEDS seeds, of every recording, with jitter or the highs shifted: how many gave the frame
    auto count = [&](double jitter, double shift, int &passed, int &tried) {
        passed = tried = 0;
        for (const Recording &r : recordings)
            for (double ppm : {-200.0, 200.0})
                for (uint32_t seed = 1; seed <= SEEDS; seed++) {
                    Play q;
                    q.ppm = ppm;
                    q.seed = seed;
                    q.jitterNs = jitter;
                    q.highShiftNs = shift;
                    tried++;
                    passed += receiveOnce(t, r, q, std::getenv("RX_REPORT") != nullptr);
                }
    };
    struct Margin {
        const char *name;
        double      jitter, shift;
    };
    for (const Margin &m : {Margin{"jitter +-8 ns", 8, 0}, Margin{"highs +10 ns", 0, 10}, Margin{"highs -10 ns", 0, -10}}) {
        int passed, tried;
        count(m.jitter, m.shift, passed, tried);
        t.check((std::string("margin ") + m.name).c_str(), static_cast<uint32_t>(passed), static_cast<uint32_t>(tried));
        std::printf("margin %s at +-200 ppm: %d of %d plays gave the frame\n", m.name, passed, tried);
    }

    if (sweep) {
        std::printf("sweep: plays at +-200 ppm, %d seeds, that gave the frame, of %zu recordings\n", SEEDS, recordings.size());
        int passed, tried;
        for (double j : {0.0, 4.0, 8.0, 10.0, 12.0, 14.0, 16.0, 20.0}) {
            count(j, 0, passed, tried);
            std::printf("  jitter +-%4.1f ns: %d/%d\n", j, passed, tried);
        }
        for (double s : {-20.0, -15.0, -10.0, -5.0, 5.0, 10.0, 15.0, 20.0}) {
            count(0, s, passed, tried);
            std::printf("  highs %+5.1f ns each side: %d/%d\n", s, passed, tried);
        }
    }
    return t.finish("PASS: EthernetRecording testbench");
}
