// The JTAG master of PioJtagTb against the Pico's PIO TAP emulator (PioJtagTapPioDut): the target is a PIO
// block running Pico/src/PioPrograms/JtagTap.pio with a stand-in for core 1 that steps the TAP a few clocks
// after every rising edge. Everything the master does and every result checked is the same as in PioJtagTb
// (the master runs with a divider of 8, the one the Pico check uses, Build/Frames/JtagSlowLoad.hex); what is new is
// that TDO now comes from the PIO program, so a wrong pin map, a TDO that is late or early, or a TDI and TMS
// sample taken at the wrong edge shows up as a wrong scan. The TAP counts are those of the model the stand-in steps.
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
#include "VPioJtagTapPioDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;
constexpr int    MAX_FRAMES  = 24;
constexpr int    MAX_SCANS   = 16;

class Bench : public HostLinkBench<VPioJtagTapPioDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) { dut.rstN = 0; }

    // bytes the FPGA sent that nobody took yet: everything counted now must be consumed already
    void markConsumed() { consumedBytes = bytesSeen; }
    uint32_t strayBytes() const { return bytesSeen - consumedBytes; }

protected:
    void beforeRisingEdge() override {
        if (dut.respValid) bytesSeen++;
        HostLinkBench::beforeRisingEdge();
    }

private:
    uint32_t bytesSeen     = 0;
    uint32_t consumedBytes = 0;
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

    // the target: write JtagTapRom into the block's program RAM, then enable it (TCK idles high by then: the pads are released)
    for (int a = 0; a < 32; a++) {
        t.dut.romAddr = a;
        t.delay(1);
        t.dut.progAddr = a;
        t.dut.progData = t.dut.instr;
        t.dut.progWrEn = 1;
        t.clocks(1);
    }
    t.dut.progWrEn    = 0;
    t.dut.wrapBottom  = t.dut.wrapBottomRom;
    t.dut.wrapTop     = t.dut.wrapTopRom;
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
    t.check("TCK clocks the TAP took", t.dut.clockCount, 196);
    t.check("entries into Test-Logic-Reset", t.dut.resetCount, 1);
    t.check("instruction scans", t.dut.irScans, 2);
    t.check("instruction bits shifted", t.dut.irBits, 8);
    t.check("data scans", t.dut.drScans, 5);
    t.check("data bits shifted", t.dut.drBits, 136);
    t.check("last instruction", t.dut.lastIr, 0xF);
    t.check("USER register", t.dut.user, 0x12345678);
    t.check("last USER write", t.dut.lastUserWrite, 0x12345678);
    t.check("TCK idles high at the end", t.dut.busValue & 1, 1);
    t.check("TDO released at the end", (t.dut.busValue >> 3) & 1, 1);

    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioJtagTapPio testbench");
}
