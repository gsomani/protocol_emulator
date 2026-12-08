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
// logic analyzer of the testbench go to Build/SwdCapture.txt (checked by Tools/SwdCapture.py).
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "HostLink.h"
#include "SwdTargetModel.h"
#include "VPioLoadCoreDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;
constexpr int    MAX_FRAMES  = 24;

class Bench : public HostLinkBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) { dut.rstN = 0; }

    // the captured samples as the SwdCapture firmware prints them, 32 to a word, the first in bit 31
    void writeCapture() {
        size_t words = (samples.size() + 31) / 32;
        std::FILE *f = std::fopen("Build/SwdCapture.txt", "w");
        if (!f) return;
        std::fprintf(f, "SwdCapture: begin words=%zu\n", words);
        for (size_t w = 0; w < words; w++) {
            uint32_t word = 0;
            for (size_t sb = 0; sb < 32 && 32 * w + sb < samples.size(); sb++) word |= static_cast<uint32_t>(samples[32 * w + sb]) << (31 - sb);
            if (w % 8 == 0) std::fprintf(f, "SwdCapture: data ");
            std::fprintf(f, "%08x", word);
            std::fputs(w % 8 == 7 || w == words - 1 ? "\n" : " ", f);
        }
        std::fputs("SwdCapture: end\n", f);
        std::fclose(f);
    }


    swdmodel::SwdTargetModel target{1};       // the debug port on the bus, WAIT for its first request
    std::vector<bool>        samples;         // the logic analyzer: SWDIO 90 ns after every falling SWCLK edge, like the Pico's SwdCapture firmware

protected:
    bool settle() override {
        HostLinkBench::settle();
        bool swclk = dut.busValue & 1, swdio = (dut.busValue >> 1) & 1;
        target.update(swclk, swdio);
        if (sampleAtNs >= 0 && nowNs() + 0.001 >= sampleAtNs) {
            samples.push_back(swdio);
            sampleAtNs = -1;
        }
        if (prevSwclk && !swclk) {
            sampleAtNs = nowNs() + 90;
            wakeAtNs(sampleAtNs);
        }
        prevSwclk = swclk;
        return drive(dut.devOe, target.driveEn << 1) | drive(dut.devOut, target.driveVal << 1);     // SWDIO is pad 1
    }

private:
    bool   prevSwclk  = true;
    double sampleAtNs = -1;         // a sample is due then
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
    t.readFrameFile(0, "Build/Frames/SwdLoad.hex");
    for (int slot = 1; slot <= frameCount; slot++) t.readFrameFile(slot, "Build/Frames/Swd_" + std::to_string(slot - 1) + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    t.check("frames read", frameCount, 13);
    t.check("load frame", t.frames[0].size() > 50, 1);
    t.check("idle SWCLK/SWDIO", t.dut.busValue, 3);

    t.sendSlot(0, "load");
    t.check("run", t.dut.run, 1);
    t.check("pad inversion off", t.dut.padOeInvertOut, 0);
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
    t.check("line resets seen", t.target.resetCount, 2);
    t.check("select sequence read as one bad request", t.target.badRequestCount, 1);
    t.check("TARGETSEL writes", t.target.tselCount, 1);
    t.check("target selected", t.target.selected, 1);
    t.check("requests", t.target.requestCount, 6);                     // TARGETSEL, DPIDR x2, CTRL/STAT x2, SELECT
    t.check("WAIT answers", t.target.waitCount, 1);
    t.check("OK answers", t.target.okCount, 4);
    t.check("data parity errors", t.target.dataParityErrors, 0);
    t.check("CTRL/STAT", t.target.ctrlStat, 0x50000000);
    t.check("SELECT", t.target.select, 0x00000010);
    t.check("last write data", t.target.lastWriteData, 0x00000010);
    t.check("SWCLK idles high at the end", t.dut.busValue & 1, 1);
    t.check("SWDIO idles low (driven by the host after a write phase)", (t.dut.busValue >> 1) & 1, 0);

    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);

    t.writeCapture();
    t.check("samples captured", t.samples.size() > 400, 1);

    return t.finish("PASS: PioSwd testbench");
}
