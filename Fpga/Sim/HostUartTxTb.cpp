// HostUartTx at 27 MHz / 115200: every bit lasts 234 clocks with the right start, data
// (LSB first) and stop levels, ready is low while a byte is on the wire, and back-to-back
// bytes are accepted as soon as ready returns. An independent receiver (UartMonitor, UartModel.h) decodes the line.
//
// C++ testbench for Verilator (top level HostUartTxDut).
#include <cstdint>
#include <cstdio>
#include <vector>

#include "ClockBench.h"
#include "UartModel.h"
#include "VHostUartTxDut.h"

namespace {

constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 50000000.0;
constexpr int    BIT_CLKS    = 234;

class Bench : public ClockBench<VHostUartTxDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.rstN  = 0;
        dut.data  = 0;
        dut.valid = 0;
    }

    // hold valid until a clock edge at which ready was high (the byte is taken then)
    void sendByte(uint8_t b) {
        dut.data  = b;
        dut.valid = 1;
        do clocks(1); while (!readyAtEdge);
        dut.valid = 0;
    }

    // measure the waveform of one byte: low start bit, 8 data bits, high stop bit
    void checkWave(uint8_t b) {
        sendByte(b);
        clocks(2);
        check("start bit low", dut.tx, 0);
        clocks(BIT_CLKS);
        uint32_t wave = 0;
        for (int k = 0; k < 8; k++) {
            wave |= static_cast<uint32_t>(dut.tx) << k;
            clocks(BIT_CLKS);
        }
        check("stop bit high", dut.tx, 1);
        check("waveform byte", wave, b);
    }

    uint32_t gotAt(size_t i) const { return i < got.size() ? got[i] : 0x100; }

    std::vector<uint8_t> got;     // every byte the monitor received
    int errCount = 0;             // frame errors it reported

protected:
    void beforeRisingEdge() override { readyAtEdge = dut.ready; }

    bool settle() override {
        if (monitor.sample(nowNs(), dut.tx)) {
            got.push_back(monitor.data);
            if (monitor.frameError) errCount++;
        }
        return false;
    }

private:
    bool readyAtEdge = false;
    uartmodel::UartMonitor monitor{2 * HALF_CLK_NS * BIT_CLKS};
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(5);
    t.dut.rstN = 1;
    t.clocks(4);
    t.check("idle high", t.dut.tx, 1);
    t.check("ready when idle", t.dut.ready, 1);

    t.checkWave(0x5A);
    t.checkWave(0xA5);
    t.clocks(300);

    // ready is low for the byte time
    t.dut.data  = 0x00;
    t.dut.valid = 1;
    t.clocks(1);
    t.dut.valid = 0;
    t.clocks(1);
    t.check("busy during byte", t.dut.ready, 0);
    t.clocks(BIT_CLKS * 10 - 1);
    t.check("ready after byte", t.dut.ready, 1);

    // back-to-back bytes, decoded by an independent receiver
    size_t base = t.got.size();
    for (uint8_t b : {0x00, 0xFF, 0x55, 0xAA, 0x3C, 0xC3}) t.sendByte(b);
    t.clocks(BIT_CLKS * 12 - 1);
    t.check("received count", t.got.size() - base, 6);
    t.check("rx 0", t.gotAt(base + 0), 0x00);  t.check("rx 1", t.gotAt(base + 1), 0xFF);
    t.check("rx 2", t.gotAt(base + 2), 0x55);  t.check("rx 3", t.gotAt(base + 3), 0xAA);
    t.check("rx 4", t.gotAt(base + 4), 0x3C);  t.check("rx 5", t.gotAt(base + 5), 0xC3);
    t.check("receiver errors", t.errCount, 0);

    return t.finish("PASS: HostUartTx testbench");
}
