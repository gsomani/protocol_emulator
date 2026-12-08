// The SWD master of PioSwdTb against the Pico's PIO SWD target emulator (PioSwdTargetPioDut): the target is a PIO
// block running Pico/src/PioPrograms/SwdTarget.pio with a stand-in for core 1 that steps the debug port a few clocks
// after every rising edge of SWCLK. The master runs with a divider of 4 (Build/Frames/SwdSlowLoad.hex). Everything the master does and every result checked is the same as in PioSwdTb;
// what is new is that SWDIO now comes from the PIO program (a wrong pin map, an answer that comes late or a sample taken
// at the wrong edge shows up as a wrong word), including the hand-over of the line between the two push-pull pads.
// The stand-in (Core1 below) serves the block's FIFOs, which PioSwdTargetPioDut brings out.
//
// SWD master through PioLoadCore at real timing (27 MHz clock, 115200 baud): the Swd program
// and the primitive frames come from Tools/PioLoad.py and Tools/PioSwd.py (Build/Frames/Swd*.hex,
// the plan with the RX word counts in Swd_rx.txt) and go in bit by bit on uartRx; the
// acknowledgements and RX words come out of uartTx. SWCLK is pad 0 and SWDIO pad 1 (PioPads,
// push-pull, with the bus pulled up) and a SwdTargetModel is the debug port.
// The script (PioSwd.py scriptPhases):
//   line reset, JTAG-to-SWD, line reset, TARGETSEL with the model's ID (nothing answers it)
//   read DPIDR       -> WAIT (the model's first answer), abort, then OK and the IDCODE 0BC12477
//   write CTRL/STAT 50000000, read it back -> F0000000 (the power-up requests are acknowledged)
//   write SELECT 00000010
// and the testbench checks every word that comes back, the bit timing the target saw (parity,
// acknowledge codes) and that the DP ended up with the written values. The samples of the
// logic analyzer of PioSwdTb go to Build/SwdCapture.txt (checked by Tools/SwdCapture.py).
//
// C++ testbench for Verilator (top level PioSwdTargetPioDut).
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "HostLink.h"
#include "PioBlockBench.h"
#include "SwdTargetModel.h"
#include "VPioSwdTargetPioDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;
constexpr int    MAX_FRAMES  = 24;
constexpr int    CPU_LATENCY = 6;           // clocks between the RX word and the step of the target

// A behavioural stand-in for core 1 of the Pico, clocked like a register on the design's clock: for every RX word of the
// target block (the SWDIO sample of a rising SWCLK edge, in bit 31) it waits CPU_LATENCY clocks, steps the debug port
// with a pulse on its own SWCLK and that sample on its SWDIO (the sample is only fed while the model does not drive)
// and pushes what the model drives after the edge, {drive, level}: bit 1 = SWDIO driven, bit 0 = its level. It takes
// three clocks plus CPU_LATENCY from the RX word to the TX word.
class Core1 {
public:
    // one rising clock edge: what the FIFOs showed before it in, the FIFO controls after it in txWrEn, txWrData, rxRdEn
    void clock(bool rstN, bool enable, bool rxEmpty, uint32_t rxData) {
        bool     nWrEn = false, nRdEn = false, nClk = modelClk;
        uint32_t nWrData = txWrData, nWord = word;
        int      nCount = count, nState = state;
        if (!rstN) {
            nState = C_IDLE;
        } else {
            switch (state) {
                case C_IDLE:
                    if (enable && !rxEmpty && !rxRdEn) { nWord = rxData;  nRdEn = true;  nCount = CPU_LATENCY;  nState = C_WAIT; }
                    break;
                case C_WAIT: if (count <= 1) nState = C_RISE; else nCount = count - 1; break;
                case C_RISE: nClk = true;  nState = C_PUSH; break;          // the rising edge: the model takes the sample
                default:                                                    // C_PUSH: the model has driven its answer by now
                    nClk    = false;
                    nWrData = static_cast<uint32_t>(target.driveEn) << 1 | target.driveVal;
                    nWrEn   = true;
                    nState  = C_IDLE;
            }
        }
        txWrEn = nWrEn;  txWrData = nWrData;  rxRdEn = nRdEn;
        modelClk = nClk;  word = nWord;  count = nCount;  state = nState;
        target.update(modelClk, target.driveEn ? target.driveVal : (word >> 31) & 1);
    }

    swdmodel::SwdTargetModel target{1};       // WAIT for its first request
    bool     txWrEn = false, rxRdEn = false;
    uint32_t txWrData = 0;

private:
    enum { C_IDLE, C_WAIT, C_RISE, C_PUSH };
    int      state = C_IDLE, count = 0;
    uint32_t word = 0;
    bool     modelClk = false;
};

class Bench : public HostLinkBench<VPioSwdTargetPioDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) { dut.rstN = 0; }


    Core1 core1;

protected:
    void beforeRisingEdge() override {
        HostLinkBench::beforeRisingEdge();
        core1.clock(dut.rstN, dut.enable, dut.rxEmpty, dut.rxData);
    }

    void afterRisingEdge() override {
        dut.txWrEn   = core1.txWrEn;
        dut.txWrData = core1.txWrData;
        dut.rxRdEn   = core1.rxRdEn;
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    // the words the script gets back, in order (see PioSwd.py scriptPhases)
    const uint32_t expected[16] = {
        0xF0000000, 0x80000000,     // TARGETSEL: ack phase and one more turnaround read a floating (high) line
        0x50000000,                 // DPIDR request: turnaround 1, ACK = WAIT (010)
        0x80000000,                 // abort: the turnaround
        0x30000000,                 // DPIDR request again: ACK = OK (001)
        0x0BC12477, 0x80000000,     // the IDCODE; its parity (0) and the turnaround
        0x30000000,                 // CTRL/STAT write request: OK
        0x80000000,                 // turnaround before the data
        0x30000000,                 // CTRL/STAT read request: OK
        0xF0000000, 0x80000000,     // 50000000 plus the two acknowledge bits; parity (0) and turnaround
        0x30000000,                 // SELECT write request: OK
        0x80000000,                 // turnaround
        0xFFFFFFFE, 0xFFFFFFFE};    // not expected

    std::vector<int> rxWords(MAX_FRAMES + 1, 0);
    int frameCount = 0;
    if (std::FILE *f = std::fopen("Build/Frames/Swd_rx.txt", "r")) {
        int n;
        while (frameCount < MAX_FRAMES && std::fscanf(f, "%d", &n) == 1) rxWords[++frameCount] = n;
        std::fclose(f);
    }
    t.readFrameFile(0, "Build/Frames/SwdSlowLoad.hex");
    for (int slot = 1; slot <= frameCount; slot++) t.readFrameFile(slot, "Build/Frames/Swd_" + std::to_string(slot - 1) + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);

    // the target: write SwdTarget.pio into the block's program RAM, then enable it (the bus idles high by then: the pads are released)
    PioProgram program = PioProgram::load("SwdTarget");
    t.check("SwdTarget fits in 32 words", program.words.size() <= 32, 1);
    for (int a = 0; a < 32; a++) {          // the program is shorter than 32 words
        t.delay(1);
        t.dut.progAddr = a;
        t.dut.progData = program.word(a);
        t.dut.progWrEn = 1;
        t.clocks(1);
    }
    t.dut.progWrEn   = 0;
    t.dut.wrapBottom = program.wrapBottom;
    t.dut.wrapTop    = program.wrapTop;
    t.check("SwdTarget wraps 0 to 5", (t.dut.wrapBottom << 8) | t.dut.wrapTop, (0 << 8) | 5);
    t.dut.enable = 1;
    t.clocks(20);
    t.check("frames read", frameCount, 13);
    t.check("load frame", t.frames[0].size() > 50, 1);
    t.check("idle SWCLK/SWDIO", t.dut.busValue, 3);

    t.sendSlot(0, "load");
    t.check("run", t.dut.run, 1);
    t.clocks(20);
    t.check("SWCLK idles high", t.dut.busValue & 1, 1);
    t.check("SWDIO released (pulled up)", (t.dut.busValue >> 1) & 1, 1);

    int ei = 0;
    for (int slot = 1; slot <= frameCount; slot++) {
        t.sendSlot(slot, "frame");
        for (int w = 0; w < rxWords[slot]; w++) {
            uint32_t got  = t.nextWord();
            uint32_t want = ei < 16 ? expected[ei] : 0xFFFFFFFE;
            t.check("word", got, want);
            if (got != want) std::printf("  (frame %d, word %d, expected index %d)\n", slot - 1, w, ei);
            ei++;
        }
    }
    t.check("all words checked", ei, 14);
    t.markConsumed();

    t.clocks(100);
    // what the debug port saw
    t.check("line resets seen", t.core1.target.resetCount, 2);
    t.check("select sequence read as one bad request", t.core1.target.badRequestCount, 1);
    t.check("TARGETSEL writes", t.core1.target.tselCount, 1);
    t.check("target selected", t.core1.target.selected, 1);
    t.check("requests", t.core1.target.requestCount, 6);                     // TARGETSEL, DPIDR x2, CTRL/STAT x2, SELECT
    t.check("WAIT answers", t.core1.target.waitCount, 1);
    t.check("OK answers", t.core1.target.okCount, 4);
    t.check("data parity errors", t.core1.target.dataParityErrors, 0);
    t.check("CTRL/STAT", t.core1.target.ctrlStat, 0x50000000);
    t.check("SELECT", t.core1.target.select, 0x00000010);
    t.check("last write data", t.core1.target.lastWriteData, 0x00000010);
    t.check("SWCLK idles high at the end", t.dut.busValue & 1, 1);
    t.check("SWDIO idles low (driven by the host after a write phase)", (t.dut.busValue >> 1) & 1, 0);

    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioSwdTargetPio testbench");
}
