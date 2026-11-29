// HostUartRx at real 27 MHz / 115200 timing: back-to-back bytes, transmitters
// 3 % slow and 3 % fast, a bad stop bit, a break, and a glitch on the idle line.
//
// C++ testbench for Verilator (top level HostUartRxDut). The timing diagram of the website
// is made from its waveform (Tools/PioTimingFigures.py).
#include <cstdint>
#include <cstdio>
#include <vector>

#include "ClockBench.h"
#include "VHostUartRxDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 50000000.0;

class Bench : public ClockBench<VHostUartRxDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.rstN = 0;
        dut.rx   = 1;
    }

    // one UART frame on rx: start bit, 8 data bits LSB first, the stop bit at stopLevel
    void sendFrame(uint8_t b, double bitNs, int stopLevel) {
        dut.rx = 0;
        delay(bitNs);
        for (int k = 0; k < 8; k++) {
            dut.rx = (b >> k) & 1;
            delay(bitNs);
        }
        dut.rx = stopLevel;
        delay(bitNs);
        dut.rx = 1;
    }

    void sendByte(uint8_t b, double bitNs) { sendFrame(b, bitNs, 1); }

    // received byte i, or a value that is no byte when fewer arrived
    uint32_t gotAt(size_t i) const { return i < got.size() ? got[i] : 0x100; }

    std::vector<uint8_t> got;     // every byte the receiver delivered
    int errCount = 0;             // frame errors it reported

protected:
    void beforeRisingEdge() override {
        if (dut.valid) got.push_back(dut.data);
        if (dut.frameError) errCount++;
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(5);
    t.dut.rstN = 1;
    t.delay(BIT_NS * 2);

    // exact baud, no gaps between frames
    size_t base = t.got.size();
    for (uint8_t b : {0x00, 0xFF, 0x55, 0xAA, 0x3C, 0x81}) t.sendByte(b, BIT_NS);
    t.delay(BIT_NS * 3);
    t.check("back-to-back count", t.got.size() - base, 6);
    t.check("byte 0", t.gotAt(base + 0), 0x00);  t.check("byte 1", t.gotAt(base + 1), 0xFF);
    t.check("byte 2", t.gotAt(base + 2), 0x55);  t.check("byte 3", t.gotAt(base + 3), 0xAA);
    t.check("byte 4", t.gotAt(base + 4), 0x3C);  t.check("byte 5", t.gotAt(base + 5), 0x81);

    // transmitter 3 % slow, then 3 % fast
    base = t.got.size();
    t.sendByte(0xA5, BIT_NS * 1.03);  t.sendByte(0x5A, BIT_NS * 1.03);
    t.sendByte(0x0F, BIT_NS * 0.97);  t.sendByte(0xF0, BIT_NS * 0.97);
    t.delay(BIT_NS * 3);
    t.check("tolerance count", t.got.size() - base, 4);
    t.check("slow 0", t.gotAt(base + 0), 0xA5);  t.check("slow 1", t.gotAt(base + 1), 0x5A);
    t.check("fast 0", t.gotAt(base + 2), 0x0F);  t.check("fast 1", t.gotAt(base + 3), 0xF0);

    // bad stop bit: one frame error, no byte, then the next byte is fine
    base = t.got.size();
    int n = t.errCount;
    t.sendFrame(0x77, BIT_NS, 0);
    t.delay(BIT_NS * 3);
    t.check("stop error count", t.errCount - n, 1);
    t.check("stop error no byte", t.got.size() - base, 0);
    t.sendByte(0x42, BIT_NS);
    t.delay(BIT_NS * 3);
    t.check("after stop error", t.gotAt(base), 0x42);

    // break: line low for 20 bit times is one error, not a stream of bytes
    base = t.got.size();
    n    = t.errCount;
    t.dut.rx = 0;
    t.delay(BIT_NS * 20);
    t.dut.rx = 1;
    t.delay(BIT_NS * 3);
    t.check("break error count", t.errCount - n, 1);
    t.check("break no bytes", t.got.size() - base, 0);
    t.sendByte(0x99, BIT_NS);
    t.delay(BIT_NS * 3);
    t.check("after break", t.gotAt(base), 0x99);

    // a quarter-bit glitch on the idle line is ignored
    base = t.got.size();
    n    = t.errCount;
    t.dut.rx = 0;
    t.delay(BIT_NS * 0.25);
    t.dut.rx = 1;
    t.delay(BIT_NS * 12);
    t.check("glitch no byte", t.got.size() - base, 0);
    t.check("glitch no error", t.errCount - n, 0);
    t.sendByte(0xC3, BIT_NS);
    t.delay(BIT_NS * 3);
    t.check("after glitch", t.gotAt(base), 0xC3);

    return t.finish("PASS: HostUartRx testbench");
}
