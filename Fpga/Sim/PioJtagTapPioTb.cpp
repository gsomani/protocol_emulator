// The JTAG master of PioJtagTb against the Pico's PIO TAP emulator (PioJtagTapPioDut): the target is a PIO
// block running Pico/src/PioPrograms/JtagTap.pio with a stand-in for core 1 that steps the TAP a few clocks
// after every rising edge. Everything the master does and every result checked is the same as in PioJtagTb
// (the master runs with a divider of 8, the one the Pico check uses, Build/Frames/JtagSlowLoad.hex); what is new is
// that TDO now comes from the PIO program, so a wrong pin map, a TDO that is late or early, or a TDI and TMS
// sample taken at the wrong edge shows up as a wrong scan. The TAP counts are those of the model the stand-in steps.
// The stand-in (Core1 below) serves the block's FIFOs, which PioJtagTapPioDut brings out.
//
// JTAG master through PioLoadCore at real timing (27 MHz clock, 115200 baud): the Jtag program
// and the primitive frames come from Tools/PioLoad.py and Tools/PioJtag.py (Build/Frames/Jtag*.hex,
// the plan with the RX word counts in Jtag_rx.txt and the scans to check in Jtag_scan.txt) and go
// in bit by bit on uartRx; the acknowledgements and RX words come out of uartTx. TCK is pad 0,
// TDI pad 1, TMS pad 2 and TDO pad 3 (PioPads, push-pull) and a JtagTapModel is the device.
// The script (PioJtag.py scriptPhases):
//   reset, read IDCODE (selected by the reset)               -> 1BA00477
//   IR <- 2 (USER)                                           -> 1 (Capture-IR loads 0001)
//   DR <- CAFEF00D, then DR <- 12345678                      -> 00000000, CAFEF00D
//   IR <- F (BYPASS), DR <- A5 (8 bits)                      -> 4A (one bit of delay)
//   idle clocks and a reset, read IDCODE again               -> 1BA00477
// The testbench joins the RX words into one stream of TDO samples (one per TCK clock), takes each
// scan's bits out of it and compares them with the value the script expects, then checks what the
// TAP model saw: the scans, the bits shifted, the entries into Test-Logic-Reset and the register
// values it ended up with.
//
// C++ testbench for Verilator (top level PioJtagTapPioDut).
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "HostLink.h"
#include "PioBlockBench.h"
#include "JtagTapModel.h"
#include "VPioJtagTapPioDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;
constexpr int    MAX_FRAMES  = 24;
constexpr int    MAX_SCANS   = 16;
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

class Bench : public HostLinkBench<VPioJtagTapPioDut> {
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

struct Scan {
    int      first;
    int      length;
    uint32_t expected;
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    std::vector<int> rxWords(MAX_FRAMES + 1, 0);
    int frameCount = 0;
    if (std::FILE *f = std::fopen("Build/Frames/Jtag_rx.txt", "r")) {
        int n;
        while (frameCount < MAX_FRAMES && std::fscanf(f, "%d", &n) == 1) rxWords[++frameCount] = n;
        std::fclose(f);
    }
    std::vector<Scan> scans;
    if (std::FILE *f = std::fopen("Build/Frames/Jtag_scan.txt", "r")) {
        Scan s;
        while (scans.size() < MAX_SCANS && std::fscanf(f, "%d %d %x", &s.first, &s.length, &s.expected) == 3) scans.push_back(s);
        std::fclose(f);
    }
    std::vector<int> primClocks;
    if (std::FILE *f = std::fopen("Build/Frames/Jtag_prims.txt", "r")) {
        int n;
        while (std::fscanf(f, "%d", &n) == 1) primClocks.push_back(n);
        std::fclose(f);
    }
    t.readFrameFile(0, "Build/Frames/JtagSlowLoad.hex");
    for (int slot = 1; slot <= frameCount; slot++) t.readFrameFile(slot, "Build/Frames/Jtag_" + std::to_string(slot - 1) + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);

    // the target: write JtagTap.pio into the block's program RAM, then enable it (the bus idles high by then: the pads are released)
    PioProgram program = PioProgram::load("JtagTap");
    t.check("JtagTap fits in 32 words", program.words.size() <= 32, 1);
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
    t.check("JtagTap wraps 1 to 6", (t.dut.wrapBottom << 8) | t.dut.wrapTop, (1 << 8) | 6);
    t.dut.enable = 1;
    t.clocks(20);
    t.check("frames read", frameCount, 9);
    t.check("scans read", static_cast<int>(scans.size()), 7);
    t.check("load frame", t.frames[0].size() > 40, 1);
    t.check("idle bus: TCK, TDI, TMS and TDO pulled up", t.dut.busValue, 0xF);

    t.sendSlot(0, "load");
    t.check("run", t.dut.run, 1);
    t.clocks(20);
    t.check("TCK idles high", t.dut.busValue & 1, 1);
    t.check("TDI idles low", (t.dut.busValue >> 1) & 1, 0);
    t.check("TMS idles low", (t.dut.busValue >> 2) & 1, 0);
    t.check("TDO released (pulled up)", (t.dut.busValue >> 3) & 1, 1);

    // every TDO sample, one per TCK clock in order: a primitive of n clocks leaves its samples in the
    // top n bits of its word, the first sample lowest
    std::vector<int> samples;
    size_t           prim = 0;
    for (int slot = 1; slot <= frameCount; slot++) {
        t.sendSlot(slot, "frame");
        for (int w = 0; w < rxWords[slot]; w++) {
            uint32_t got = t.nextWord();
            int      n   = prim < primClocks.size() ? primClocks[prim] : 16;
            prim++;
            for (int k = 0; k < n; k++) samples.push_back((got >> (32 - n + k)) & 1);
        }
    }
    t.check("RX words", static_cast<int>(prim), static_cast<int>(primClocks.size()));
    t.markConsumed();

    for (const Scan &s : scans) {
        uint32_t got = 0;
        for (int k = 0; k < s.length && s.first + k < static_cast<int>(samples.size()); k++) got |= static_cast<uint32_t>(samples[s.first + k]) << k;
        t.check("scan result", got, s.expected);
        if (got != s.expected) std::printf("  (scan at clock %d, %d bits)\n", s.first, s.length);
    }

    t.clocks(100);
    // what the TAP saw
    t.check("TCK clocks sent", static_cast<int>(samples.size()), 196);
    t.check("TCK clocks the TAP took", t.core1.tap.clockCount, 196);
    t.check("entries into Test-Logic-Reset", t.core1.tap.resetCount, 1);
    t.check("instruction scans", t.core1.tap.irScans, 2);
    t.check("instruction bits shifted", t.core1.tap.irBits, 8);
    t.check("data scans", t.core1.tap.drScans, 5);
    t.check("data bits shifted", t.core1.tap.drBits, 136);
    t.check("last instruction", t.core1.tap.lastIr, 0xF);
    t.check("USER register", t.core1.tap.user, 0x12345678);
    t.check("last USER write", t.core1.tap.lastUserWrite, 0x12345678);
    t.check("TCK idles high at the end", t.dut.busValue & 1, 1);
    t.check("TDO released at the end", (t.dut.busValue >> 3) & 1, 1);

    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioJtagTapPio testbench");
}
