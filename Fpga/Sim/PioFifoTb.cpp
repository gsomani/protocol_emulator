// PioFifo against a reference queue, under random traffic, at the depth it was built with (-DFIFO_DEPTH, and the module
// parameter DEPTH: the Makefile builds it for 2, 8, 64 and 512; the last two are block RAM).
// On every clock, before the edge, the FIFO must show exactly what a plain queue of its depth would:
//   full when the queue holds DEPTH words, empty when it holds none, level the queue's size, and while it is not empty
//   rdData the oldest word (first-word fall-through, which the PIO engine relies on: a pull takes the word on the clock it sees it).
// The traffic comes in phases that reach the corners: filling against a reader that is mostly idle, draining, a push and a pop
// on the same clock at every level including empty, one word and full, a write into a full FIFO and a read from an empty one
// (both must be ignored), bursts, and a clear at random moments (dropping everything).
//
// C++ testbench for Verilator (top level PioFifo itself, no wrapper: it has plain ports).
#include <cstdint>
#include <cstdio>
#include <deque>
#include <random>

#include "ClockBench.h"
#include "VPioFifo.h"

namespace {

constexpr double HALF_CLK_NS = 18.5185;
constexpr double TIMEOUT_NS  = 2000000000.0;
#ifndef FIFO_DEPTH
#error "build with -DFIFO_DEPTH=<the DEPTH of the PioFifo>"
#endif
constexpr int    DEPTH       = FIFO_DEPTH;

class Bench : public ClockBench<VPioFifo> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS), rng(12345) {
        dut.rstN = 0;
        dut.clear = 0;
        dut.wrEn = 0;
        dut.rdEn = 0;
    }

    // what the testbench does to the inputs for the next edge: a probability of write and of read
    int writeChance  = 50;
    int readChance   = 50;
    int clearChance  = 0;                       // out of 100000
    long checks = 0, mismatches = 0;
    long maxLevel = 0, popped = 0, wroteWhenFull = 0, readWhenEmpty = 0, bothAtOnce = 0;
    bool modelOn = false;

protected:
    void beforeRisingEdge() override {
        if (!modelOn) return;
        // the inputs the DUT sees at this edge (set here, before it)
        dut.clear  = static_cast<int>(rng() % 100000) < clearChance;
        dut.wrEn   = static_cast<int>(rng() % 100) < writeChance;
        dut.rdEn   = static_cast<int>(rng() % 100) < readChance;
        dut.wrData = rng();
        checks++;
        const bool ok = dut.full == (model.size() == static_cast<size_t>(DEPTH)) && dut.empty == model.empty() &&
                        dut.level == model.size() && (model.empty() || dut.rdData == model.front());
        if (!ok && mismatches++ < 10)
            std::printf("MISMATCH depth %d at clock %ld: full %u empty %u level %u data %08x, model size %zu front %08x\n", DEPTH, checks,
                        dut.full, dut.empty, dut.level, dut.rdData, model.size(), model.empty() ? 0 : model.front());
        // the edge: what the inputs set before it do to the queue
        if (dut.clear) {
            model.clear();
        } else {
            const bool doWr = dut.wrEn && model.size() < static_cast<size_t>(DEPTH);
            const bool doRd = dut.rdEn && !model.empty();
            if (dut.wrEn && !doWr) wroteWhenFull++;
            if (dut.rdEn && !doRd) readWhenEmpty++;
            if (doWr && doRd) bothAtOnce++;
            if (doRd) { model.pop_front(); popped++; }
            if (doWr) model.push_back(dut.wrData);
            if (static_cast<long>(model.size()) > maxLevel) maxLevel = model.size();
        }
    }

private:
    std::mt19937        rng;
    std::deque<uint32_t> model;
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
        t.writeChance = p.wr;
        t.readChance  = p.rd;
        t.clearChance = p.clear;
        t.clocks(p.clocks);
    }
    t.modelOn = false;

    t.check("mismatches", static_cast<int>(t.mismatches), 0);
    std::printf("depth %3d: reached level %ld, %ld words popped, %ld writes into full, %ld reads from empty, %ld push+pop on one clock\n", DEPTH,
                t.maxLevel, t.popped, t.wroteWhenFull, t.readWhenEmpty, t.bothAtOnce);
    t.check("reached full", t.maxLevel, DEPTH);
    t.check("popped plenty", t.popped > 20000, 1);
    t.check("write into full exercised", t.wroteWhenFull > 0, 1);
    t.check("read from empty exercised", t.readWhenEmpty > 0, 1);
    t.check("push and pop together exercised", t.bothAtOnce > 100, 1);
    return t.finish("PASS: PioFifo testbench");
}
