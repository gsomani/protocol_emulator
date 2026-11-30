// PioFifo against a reference queue, at depths 2, 8, 64 and 512 (the last two are block RAM), under random traffic.
// On every clock, before the edge, each instance must show exactly what a plain queue of its depth would:
//   full when the queue holds DEPTH words, empty when it holds none, level the queue's size, and while it is not empty
//   rdData the oldest word (first-word fall-through, which the PIO engine relies on: a pull takes the word on the clock it sees it).
// The traffic comes in phases that reach the corners: filling against a reader that is mostly idle, draining, a push and a pop
// on the same clock at every level including empty, one word and full, a write into a full FIFO and a read from an empty one
// (both must be ignored), bursts, and a clear at random moments (dropping everything).
//
// C++ testbench for Verilator (top level PioFifoDut).
#include <cstdint>
#include <cstdio>
#include <deque>
#include <random>

#include "ClockBench.h"
#include "VPioFifoDut.h"

namespace {

constexpr double HALF_CLK_NS = 18.5185;
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    DEPTHS[4]   = {2, 8, 64, 512};

class Bench : public ClockBench<VPioFifoDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS), rng(12345) {
        dut.rstN = 0;
        dut.clear = 0;
        dut.wrEn = 0;
        dut.rdEn = 0;
    }

    // what the testbench does to the inputs for the next edge: a probability of write and of read per instance
    int writeChance[4] = {50, 50, 50, 50};
    int readChance[4]  = {50, 50, 50, 50};
    int clearChance    = 0;                     // out of 100000
    long checks = 0, mismatches = 0;
    long maxLevel[4] = {0, 0, 0, 0};
    long popped[4] = {0, 0, 0, 0};
    long wroteWhenFull[4] = {0, 0, 0, 0}, readWhenEmpty[4] = {0, 0, 0, 0}, bothAtOnce[4] = {0, 0, 0, 0};
    bool modelOn = false;

protected:
    void beforeRisingEdge() override {
        if (!modelOn) return;
        // the inputs the DUT sees at this edge (set here, before it)
        uint32_t clearBits = 0, wrBits = 0, rdBits = 0;
        for (int i = 0; i < 4; i++) {
            if (static_cast<int>(rng() % 100000) < clearChance) clearBits |= 1u << i;
            if (static_cast<int>(rng() % 100) < writeChance[i]) wrBits |= 1u << i;
            if (static_cast<int>(rng() % 100) < readChance[i]) rdBits |= 1u << i;
        }
        dut.clear = clearBits;
        dut.wrEn  = wrBits;
        dut.rdEn  = rdBits;
        dut.wrData0 = rng();
        dut.wrData1 = rng();
        dut.wrData2 = rng();
        dut.wrData3 = rng();
        const uint32_t full  = dut.full, empty = dut.empty;
        const uint32_t rd[4] = {dut.rdData0, dut.rdData1, dut.rdData2, dut.rdData3};
        const uint32_t lv[4] = {dut.level0, dut.level1, dut.level2, dut.level3};
        for (int i = 0; i < 4; i++) {
            std::deque<uint32_t> &q = model[i];
            checks++;
            bool ok = ((full >> i) & 1) == (q.size() == static_cast<size_t>(DEPTHS[i])) && ((empty >> i) & 1) == q.empty() &&
                      lv[i] == q.size() && (q.empty() || rd[i] == q.front());
            if (!ok && mismatches++ < 10)
                std::printf("MISMATCH depth %d at clock %ld: full %u empty %u level %u data %08x, model size %zu front %08x\n", DEPTHS[i],
                            checks / 4, (full >> i) & 1, (empty >> i) & 1, lv[i], rd[i], q.size(), q.empty() ? 0 : q.front());
            // the edge: what the inputs set before it do to the queue
            const bool clr = (dut.clear >> i) & 1, wr = (dut.wrEn >> i) & 1, rdEn = (dut.rdEn >> i) & 1;
            const uint32_t wdata = i == 0 ? dut.wrData0 : i == 1 ? dut.wrData1 : i == 2 ? dut.wrData2 : dut.wrData3;
            if (clr) {
                q.clear();
            } else {
                bool doWr = wr && q.size() < static_cast<size_t>(DEPTHS[i]);
                bool doRd = rdEn && !q.empty();
                if (wr && !doWr) wroteWhenFull[i]++;
                if (rdEn && !doRd) readWhenEmpty[i]++;
                if (doWr && doRd) bothAtOnce[i]++;
                if (doRd) { q.pop_front(); popped[i]++; }
                if (doWr) q.push_back(wdata);
                if (static_cast<long>(q.size()) > maxLevel[i]) maxLevel[i] = q.size();
            }
        }
    }

private:
    std::mt19937        rng;
    std::deque<uint32_t> model[4];
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);
    t.clocks(5);
    t.dut.rstN = 1;
    t.clocks(2);
    t.modelOn = true;

    struct Phase { const char *name; int wr, rd, clear, clocks; };
    const Phase phases[] = {
        {"balanced",                       50, 50,   0, 20000},
        {"fill against a slow reader",     90, 10,   0, 20000},
        {"drain against a slow writer",    10, 90,   0, 20000},
        {"push and pop every clock",      100, 100,  0, 20000},
        {"always write, rarely read",     100,  3,   0, 30000},
        {"always read, rarely write",       3, 100,  0, 30000},
        {"random with clears",             60, 55, 150, 60000},
        {"bursts at both ends",            80, 20,   0, 10000},
        {"bursts at both ends, reversed",  20, 80,   0, 10000},
        {"nearly always full",             99, 40,   0, 30000},
    };
    for (const Phase &p : phases) {
        for (int i = 0; i < 4; i++) { t.writeChance[i] = p.wr; t.readChance[i] = p.rd; }
        t.clearChance = p.clear;
        t.clocks(p.clocks);
    }
    t.modelOn = false;

    t.check("mismatches", static_cast<int>(t.mismatches), 0);
    for (int i = 0; i < 4; i++) {
        std::printf("depth %3d: reached level %ld, %ld words popped, %ld writes into full, %ld reads from empty, %ld push+pop on one clock\n", DEPTHS[i],
                    t.maxLevel[i], t.popped[i], t.wroteWhenFull[i], t.readWhenEmpty[i], t.bothAtOnce[i]);
        t.check("reached full", t.maxLevel[i], DEPTHS[i]);
        t.check("popped plenty", t.popped[i] > 20000, 1);
        t.check("write into full exercised", t.wroteWhenFull[i] > 0, 1);
        t.check("read from empty exercised", t.readWhenEmpty[i] > 0, 1);
        t.check("push and pop together exercised", t.bothAtOnce[i] > 100, 1);
    }
    return t.finish("PASS: PioFifo testbench");
}
