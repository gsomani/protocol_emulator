// FrameParser + ProgramLoader + DataPush, fed bytes directly. A load frame starts the
// "engine" (run); data frames then push words into a stub of a staged TX FIFO: the words written wait
// until a commit (only then are they `pushed` here) or a drop. Checks: refused with
// status 5 while stopped, pushed words and status 0, a data frame leaves the running
// program alone, refused with status 6 when the FIFO is too full, bad checksum / length /
// timeout push nothing, and the largest frame (8 words).
//
// C++ testbench for Verilator (top level DataPushDut).
#include <cstdint>
#include <cstdio>
#include <vector>

#include "ClockBench.h"
#include "FrameBuild.h"
#include "VDataPushDut.h"

namespace {

constexpr double HALF_CLK_NS = 5.0;
constexpr double TIMEOUT_NS  = 5000000.0;

class Bench : public ClockBench<VDataPushDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.rstN      = 0;
        dut.byteValid = 0;
        dut.byteData  = 0;
        dut.txLevel   = 0;
    }

    void sendRange(int first, int last) {
        for (int i = first; i <= last; i++) {
            dut.byteData  = fb.frame[i];
            dut.byteValid = 1;
            clocks(1);
            dut.byteValid = 0;
            clocks(3);
        }
    }

    void sendFrame() {
        sendRange(0, fb.frameBytes() - 1);
        clocks(5);
    }

    uint32_t pushedAt(size_t i) const { return i < pushed.size() ? pushed[i] : 0xDEADBEEF; }

    FrameBuild fb;
    std::vector<uint32_t> pushed, waiting;      // committed words; words written since the last commit or drop
    int commitCount = 0;
    int doneCount = 0, badCount = 0;
    uint32_t lastDone = 7, lastBad = 7;

protected:
    void beforeRisingEdge() override {
        if (dut.txWrEn) waiting.push_back(dut.txWrData);
        if (dut.txCommit) {
            pushed.insert(pushed.end(), waiting.begin(), waiting.end());
            waiting.clear();
            commitCount++;
        }
        if (dut.txDrop) waiting.clear();
        if (dut.done) {
            doneCount++;
            lastDone = dut.doneStatus;
        }
        if (dut.endBad) {
            badCount++;
            lastBad = dut.status;
        }
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(5);
    t.dut.rstN = 1;
    t.clocks(5);

    // engine stopped: refused with status 5, nothing pushed
    t.fb.buildData(3, 3);  t.sendFrame();
    t.check("stopped done", t.doneCount, 1);  t.check("stopped status", t.lastDone, 5);
    t.check("stopped pushed", t.pushed.size(), 0);

    t.fb.good(3);  t.sendFrame();
    t.check("run", t.dut.run, 1);

    // running: words pushed in order, status 0, engine keeps running
    t.fb.buildData(3, 3);  t.sendFrame();
    t.check("done count", t.doneCount, 2);  t.check("done status", t.lastDone, 0);
    t.check("pushed count", t.pushed.size(), 3);
    for (int i = 0; i < 3; i++) t.check("pushed word", t.pushedAt(i), FrameBuild::dataWord(i));
    t.check("run kept", t.dut.run, 1);

    // FIFO nearly full (level 6 + 3 words > 8): refused whole, status 6
    size_t base = t.pushed.size();
    t.dut.txLevel = 6;
    t.fb.buildData(3, 3);  t.sendFrame();
    t.check("full status", t.lastDone, 6);  t.check("full pushed", t.pushed.size() - base, 0);  t.check("dropped", t.waiting.size(), 0);
    t.dut.txLevel = 5;                                    // 5 + 3 = 8 fits exactly
    t.fb.buildData(3, 3);  t.sendFrame();
    t.check("exact fit status", t.lastDone, 0);  t.check("exact fit pushed", t.pushed.size() - base, 3);
    t.dut.txLevel = 0;

    // bad checksum: nothing pushed, status 1
    base = t.pushed.size();
    t.fb.buildData(2, 2);  t.fb.frame.back() ^= 0x10;  t.sendFrame();
    t.check("bad checksum status", t.lastBad, 1);  t.check("bad checksum pushed", t.pushed.size() - base, 0);  t.check("dropped", t.waiting.size(), 0);

    // bad lengths: 0 and 9 words, status 3
    t.fb.buildData(0, 0);  t.sendRange(0, 3);  t.clocks(5);
    t.check("zero length status", t.lastBad, 3);
    t.fb.buildData(9, 0);  t.sendRange(0, 3);  t.clocks(5);
    t.check("long length status", t.lastBad, 3);  t.check("bad count", t.badCount, 3);

    // truncated frame: times out (status 4), nothing pushed
    t.fb.buildData(3, 3);  t.sendRange(0, 8);  t.clocks(260);
    t.check("timeout status", t.lastBad, 4);  t.check("timeout pushed", t.pushed.size() - base, 0);  t.check("dropped", t.waiting.size(), 0);

    // largest frame: 8 words
    base = t.pushed.size();
    t.fb.buildData(8, 8);  t.sendFrame();  t.clocks(10);          // all eight committed at once after the checksum
    t.check("max status", t.lastDone, 0);  t.check("max pushed", t.pushed.size() - base, 8);
    for (int i = 0; i < 8; i++) t.check("max word", t.pushedAt(base + i), FrameBuild::dataWord(i));
    t.check("run still", t.dut.run, 1);
    t.check("nothing left waiting", t.waiting.size(), 0);

    return t.finish("PASS: DataPush testbench");
}
