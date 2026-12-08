// The SWD master of PioSwdTb against the Pico's PIO SWD target emulator (PioSwdTargetPioDut): the target is a PIO
// block running Pico/src/PioPrograms/SwdTarget.pio with a stand-in for core 1 that steps the debug port a few clocks
// after every rising edge of SWCLK. The master runs with a divider of 4 (Build/Frames/SwdSlowLoad.hex). The script and
// every check are those of PioSwdTb (SwdScript.h); what is new is that SWDIO now comes from the PIO program (a wrong pin
// map, an answer that comes late or a sample taken at the wrong edge shows up as a wrong word), including the hand-over
// of the line between the two push-pull pads.
// The stand-in (Core1 below) serves the block's FIFOs, which PioSwdTargetPioDut brings out.
//
// C++ testbench for Verilator (top level PioSwdTargetPioDut).
#include <cstdint>

#include "PicoTargetBench.h"
#include "SwdScript.h"
#include "SwdTargetModel.h"
#include "VPioSwdTargetPioDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;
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

using Bench = Core1Bench<VPioSwdTargetPioDut, Core1>;

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS);
    // the target: SwdTarget.pio, enabled once the bus idles high (the master's pads are released)
    swdscript::runSwdScript(t, "Build/Frames/SwdSlowLoad.hex", t.core1.target, [&t] { startTarget(t, "SwdTarget", 0, 5); });
    return t.finish("PASS: PioSwdTargetPio testbench");
}
