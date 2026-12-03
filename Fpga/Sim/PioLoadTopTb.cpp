// The board top level PioLoadTop with a MOSI -> MISO jumper (the hardware T4
// loopback): load SpiCpha0 over the serial line, send eight bytes, and they come
// back unchanged through the SPI pins. Also checks the pad cells (a released
// pin floats high through the pull-up) and the status LEDs.
//
// C++ testbench for Verilator (top level PioLoadTopDut).
#include <cstdint>
#include <cstdio>
#include <vector>

#include "HostLink.h"
#include "VPioLoadTopDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 3000000;

class Bench : public HostLinkBench<VPioLoadTopDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) {
        dut.keyRstN = 0;
    }

    // response byte i, or a value that is no byte when it never arrived
    uint32_t rawAt(size_t i) const { return i < raw.size() ? raw[i] : 0x100; }

    // wait until n bytes in all have arrived
    void waitRaw(size_t n) {
        for (int t = 0; raw.size() < n && t < WAIT_CLOCKS; t++) clocks(1);
    }

    void sendFrame(const std::vector<uint8_t> &frame, int corruptIdx) {
        for (size_t i = 0; i < frame.size(); i++) sendUartByte(static_cast<int>(i) == corruptIdx ? frame[i] ^ 0x08 : frame[i]);
    }

    uint32_t led(int n) const { return (dut.ledN >> n) & 1; }

    std::vector<uint8_t> raw;     // every byte the FPGA sent

protected:
    void beforeRisingEdge() override {
        HostLinkBench::beforeRisingEdge();
        if (dut.respValid) raw.push_back(dut.respData);
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.readFrameFile(0, "Build/Frames/SpiCpha0.hex");
    t.readFrameFile(1, "Build/Frames/DataEight.hex");
    t.readFrameFile(2, "Build/Frames/DataDeep.hex");
    const std::vector<uint8_t> &loadFrame = t.frames[0];
    const std::vector<uint8_t> &dataFrame = t.frames[1];
    const int loadLen = static_cast<int>(loadFrame.size());

    t.clocks(5);
    t.dut.keyRstN = 1;
    t.clocks(40);
    t.check("led run off", t.led(0), 1);
    t.check("released pin floats high", t.dut.pad3, 1);

    t.sendFrame(loadFrame, -1);
    t.waitRaw(6);
    t.check("load ack status", t.rawAt(4), 0);
    t.check("led run on", t.led(0), 0);
    t.check("led rejected off", t.led(1), 1);
    t.check("led activity on", t.led(3), 0);

    t.sendFrame(dataFrame, -1);
    t.waitRaw(12);
    t.check("data ack status", t.rawAt(10), 0);
    // words come back in one or more frames after the ack
    uint32_t words = 0;
    size_t i = 12;
    while (words < 8) {
        t.waitRaw(i + 4);
        if (t.raw.size() < i + 4) {
            t.errors++;
            std::puts("FAIL: no data frame");
            break;
        }
        size_t n = t.raw[i + 3];
        t.waitRaw(i + 5 + 4 * n);
        for (size_t k = 0; k < n; k++) {
            t.check("loopback byte", t.rawAt(i + 7 + 4 * k) << 24 | t.rawAt(i + 6 + 4 * k) << 16 | t.rawAt(i + 5 + 4 * k) << 8 | t.rawAt(i + 4 + 4 * k), words + 1);
            words++;
        }
        i += 5 + 4 * n;
    }

    // the largest data frame, 64 words, twice: all of them come back in order, in frames of up to 64 words
    for (int round = 0; round < 2; round++) {
        t.sendFrame(t.frames[2], -1);
        t.waitRaw(i + 6);
        t.check("deep ack status", t.rawAt(i + 4), 0);
        i += 6;
        uint32_t got = 0;
        while (got < 64) {
            t.waitRaw(i + 4);
            if (t.raw.size() < i + 4) {
                t.errors++;
                std::puts("FAIL: no deep data frame");
                break;
            }
            size_t n = t.raw[i + 3];
            t.waitRaw(i + 5 + 4 * n);
            for (size_t k = 0; k < n; k++) {
                t.check("deep loopback byte", t.rawAt(i + 7 + 4 * k) << 24 | t.rawAt(i + 6 + 4 * k) << 16 | t.rawAt(i + 5 + 4 * k) << 8 | t.rawAt(i + 4 + 4 * k), got + 1);
                got++;
            }
            i += 5 + 4 * n;
        }
        t.check("deep words", got, 64);
    }

    // a corrupted frame lights the rejected LED until the next good load
    t.sendFrame(loadFrame, loadLen - 2);
    t.waitRaw(loadLen + 1);
    t.clocks(200);
    t.check("led rejected on", t.led(1), 0);
    t.check("led run off after reject", t.led(0), 1);
    t.sendFrame(loadFrame, -1);
    t.clocks(400);
    t.check("led rejected cleared", t.led(1), 1);
    t.check("led run back", t.led(0), 0);
    t.check("led uart error off", t.led(2), 1);

    return t.finish("PASS: PioLoadTop testbench");
}
