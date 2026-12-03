// The Tiny Tapeout ASIC top level (tt_um_pioEmulator, 5 MHz): a load frame over the UART pin starts a program on the pads,
// a bad checksum is rejected, a pad input reaches the engine, and the 4-word data frame limit holds.
// The same checks as test/test.py (cocotb, run by the Tiny Tapeout CI), here in the local `make loaderSim`.
//
// C++ testbench for Verilator (top level PioAsicDut). Frames: Tools/AsicFrames.py.
#include <cstdint>
#include <cstdio>

#include "HostLink.h"
#include "VPioAsicDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud (the design divides 5 MHz by 43: 0.9 % fast, well inside the receiver's margin)
constexpr double HALF_CLK_NS = 100.0;       // 5 MHz
constexpr double TIMEOUT_NS  = 4000000000.0;
constexpr int    WAIT_CLOCKS = 200000;
constexpr uint32_t RUN_LED = 1u << 1, REJECTED_LED = 1u << 2;      // uoOut bits (bit 0 is the UART output)

class Bench : public HostLinkBench<VPioAsicDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) {
        dut.rst_n = 0;
        dut.uioIn = 0;
    }

    void sendFrame(size_t slot) {
        for (uint8_t b : frames[slot]) sendUartByte(b);
    }

    // levels of uioOut bit 0 seen over `n` clocks: bit 0 = seen low, bit 1 = seen high
    uint32_t pin0Levels(int n) {
        uint32_t seen = 0;
        for (int i = 0; i < n; i++) {
            clocks(1);
            seen |= 1u << (dut.uioOut & 1);
        }
        return seen;
    }

    uint32_t led(uint32_t bit) const { return (dut.uoOut & bit) ? 1 : 0; }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);
    const char *names[] = {"Blink", "BlinkBad", "Pin", "Data4", "Data5"};
    for (size_t i = 0; i < 5; i++) t.readFrameFile(i, std::string("Build/Frames/Asic") + names[i] + ".hex");
    enum { BLINK, BLINK_BAD, PIN, DATA4, DATA5 };

    t.clocks(10);
    t.dut.rst_n = 1;
    t.clocks(20);
    t.check("pads released before a program runs", t.dut.uioOe, 0);
    t.check("run led off", t.led(RUN_LED), 0);

    t.sendFrame(BLINK);
    t.expectAck(0, "blink load");
    t.check("run led on", t.led(RUN_LED), 1);
    t.check("pin 0 driven", t.dut.uioOe & 1, 1);
    t.check("pin 0 toggles", t.pin0Levels(40), 3);

    // data frames: up to 4 words fit the ASIC's FIFOs, 5 are refused as too long (status 3)
    t.sendFrame(DATA4);
    t.expectAck(0, "4-word data");
    t.sendFrame(DATA5);
    t.expectAck(3, "5-word data");

    // a bad checksum stops the engine and lights the rejected LED
    t.sendFrame(BLINK_BAD);
    t.expectAck(1, "bad checksum");
    t.check("run led off after reject", t.led(RUN_LED), 0);
    t.check("rejected led on", t.led(REJECTED_LED), 1);
    t.check("pads released after reject", t.dut.uioOe, 0);

    // a good load clears the rejected LED; with pad 1 high, `jmp pin` keeps pin 0 low
    t.dut.uioIn = 0x02;
    t.sendFrame(PIN);
    t.expectAck(0, "pin load");
    t.check("rejected led cleared", t.led(REJECTED_LED), 0);
    t.check("pin 1 high keeps pin 0 low", t.pin0Levels(40), 1);

    t.check("no unexpected acknowledgements", t.pendingAcks(), 0);
    return t.finish("PASS: PioAsic testbench");
}
