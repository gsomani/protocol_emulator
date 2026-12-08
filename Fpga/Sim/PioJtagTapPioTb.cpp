// The JTAG master of PioJtagTb against the Pico's PIO TAP emulator (PioJtagTapPioDut): the target is a PIO
// block running Pico/src/PioPrograms/JtagTap.pio with a stand-in for core 1 that steps the TAP a few clocks
// after every rising edge. The script and every check are those of PioJtagTb (JtagScript.h; the master runs with a
// divider of 8, the one the Pico check uses, Build/Frames/JtagSlowLoad.hex); what is new is
// that TDO now comes from the PIO program, so a wrong pin map, a TDO that is late or early, or a TDI and TMS
// sample taken at the wrong edge shows up as a wrong scan. The TAP counts are those of the model the stand-in steps.
// The stand-in (Core1 below) serves the block's FIFOs, which PioJtagTapPioDut brings out.
//
// C++ testbench for Verilator (top level PioJtagTapPioDut).
#include <cstdint>

#include "JtagScript.h"
#include "JtagTapModel.h"
#include "PicoTargetBench.h"
#include "VPioJtagTapPioDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;
constexpr int    CPU_LATENCY = 6;           // clocks between the RX word and the step of the TAP

// A behavioural stand-in for core 1 of the Pico, clocked like a register on the design's clock: for every RX word of the
// target block (TDI in bit 30 and TMS in bit 31, sampled at a rising TCK edge) it waits CPU_LATENCY clocks, steps the
// TAP with a pulse on its own TCK (high with TDI and TMS set, then low: the low edge updates its TDO) and pushes the
// word for the next falling edge, {drive, level}: bit 1 = TDO enabled, bit 0 = its level.
class Core1 {
public:
    // one rising clock edge: what the FIFOs showed before it in, the FIFO controls after it in txWrEn, txWrData, rxRdEn
    void clock(bool rstN, bool enable, bool rxEmpty, uint32_t rxData) {
        bool     nWrEn = false, nRdEn = false, nPending = txPending, nTck = tck, nTdi = tdi, nTms = tms;
        uint32_t nWrData = txWrData, nWord = word;
        int      nCount = count, nState = state;
        if (!rstN) {
            nState = C_INIT;
        } else {
            switch (state) {
                case C_INIT:                                 // the first falling edge needs a word already: TDO released
                    if (enable) { nWrData = 0;  nWrEn = true;  nState = C_IDLE; }
                    break;
                case C_IDLE:
                    if (!rxEmpty && !rxRdEn) { nWord = rxData;  nRdEn = true;  nCount = CPU_LATENCY;  nState = C_WAIT; }
                    break;
                case C_WAIT: if (count <= 1) nState = C_RISE; else nCount = count - 1; break;
                case C_RISE: nTdi = (word >> 30) & 1;  nTms = (word >> 31) & 1;  nState = C_FALL; break;
                case C_FALL: nTck = true;  nState = C_PUSH; break;       // rising edge: the TAP takes the clock
                default:     nTck = false;  nState = C_IDLE;  nPending = true; break;   // C_PUSH, falling edge: its TDO updates
            }
        }
        // the word for the next falling edge, one clock after the TAP's TDO has updated
        if (txPending && !txWrEn && state == C_IDLE) {
            nWrData  = static_cast<uint32_t>(tap.tdoEnable) << 1 | tap.tdoValue;
            nWrEn    = true;
            nPending = false;
        }
        txWrEn = nWrEn;  txWrData = nWrData;  rxRdEn = nRdEn;  txPending = nPending;
        tck = nTck;  tdi = nTdi;  tms = nTms;  word = nWord;  count = nCount;  state = nState;
        tap.update(tck, tdi, tms);
    }

    jtagmodel::JtagTapModel tap;
    bool     txWrEn = false, rxRdEn = false;
    uint32_t txWrData = 0;

private:
    enum { C_INIT, C_IDLE, C_WAIT, C_RISE, C_FALL, C_PUSH };
    int      state = C_INIT, count = 0;
    uint32_t word = 0;
    bool     txPending = false, tck = false, tdi = false, tms = false;
};

using Bench = Core1Bench<VPioJtagTapPioDut, Core1>;

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS);
    // the target: JtagTap.pio, enabled once the bus idles high (the master's pads are released)
    jtagscript::runJtagScript(t, "Build/Frames/JtagSlowLoad.hex", t.core1.tap, [&t] { startTarget(t, "JtagTap", 1, 6); });
    return t.finish("PASS: PioJtagTapPio testbench");
}
