// SWD master through PioLoadCore at real timing (27 MHz clock, 115200 baud) against a SwdTargetModel, the debug port on
// SWDIO (pad 1). The script and its checks are those of SwdScript.h, shared with PioSwdTargetPioTb. The samples of the
// logic analyzer of the testbench go to Build/SwdCapture.txt (checked by Tools/SwdCapture.py).
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include <cstdint>
#include <cstdio>
#include <vector>

#include "HostLink.h"
#include "SwdScript.h"
#include "SwdTargetModel.h"
#include "VPioLoadCoreDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;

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
    swdscript::runSwdScript(t, "Build/Frames/SwdLoad.hex", t.target, [] {});

    t.writeCapture();
    t.check("samples captured", t.samples.size() > 400, 1);

    return t.finish("PASS: PioSwd testbench");
}
