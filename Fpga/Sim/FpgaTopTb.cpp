// FpgaTop echo test at real timing: 27 MHz clock, 115200 baud 8N1. Sends bytes
// into uartRx and decodes what the PIO engines send back on uartTx.
//
// C++ testbench for Verilator (top level FpgaTop itself). The uartTx decoder runs on the clock:
// it notes the falling edge and samples every bit in the middle of the bit time.
#include <cstdint>
#include <cstdio>
#include <vector>

#include "ClockBench.h"
#include "VFpgaTop.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 50000000.0;

class Bench : public ClockBench<VFpgaTop> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.keyRstN = 1;          // the power-on reset does the rest
        dut.uartRx = 1;
        dut.pmodRx = 1;
    }

    // one frame on a receive pin: start bit, 8 data bits LSB first, stop bit
    template <class Set>
    void sendOn(Set set, uint8_t b) {
        set(0);
        delay(BIT_NS);
        for (int k = 0; k < 8; k++) {
            set((b >> k) & 1);
            delay(BIT_NS);
        }
        set(1);
        delay(BIT_NS);
    }

    void sendByte(uint8_t b) { sendOn([this](int v) { dut.uartRx = v; }, b); }
    void sendByteOnPmod(uint8_t b) { sendOn([this](int v) { dut.pmodRx = v; }, b); }

    std::vector<uint8_t> got;     // every byte decoded on uartTx

protected:
    void beforeRisingEdge() override {
        // the echo drives both transmit pins identically
        if (dut.uartTx != dut.pmodTx) {
            errors++;
            std::puts("FAIL: uartTx != pmodTx");
        }
        double now = nowNs();
        if (receiving) {
            while (receiving && now >= nextSampleNs) {
                if (bitIdx < 8) {
                    cur |= dut.uartTx << bitIdx;
                    bitIdx++;
                    nextSampleNs += BIT_NS;
                } else {
                    if (dut.uartTx != 1) {
                        errors++;
                        std::puts("FAIL: bad stop bit");
                    }
                    got.push_back(cur);
                    receiving = false;
                }
            }
        } else if (prevTx && !dut.uartTx) {
            receiving    = true;
            cur          = 0;
            bitIdx       = 0;
            nextSampleNs = now + BIT_NS * 1.5;
        }
        prevTx = dut.uartTx;
    }

private:
    bool    prevTx    = true;
    bool    receiving = false;
    int     bitIdx    = 0;
    uint8_t cur       = 0;
    double  nextSampleNs = 0;
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    const uint8_t sent[8] = {0x41, 0x55, 0x0F, 0xC3, 0x5A, 0x00, 0xFF, 0x96};
    t.delay(20 * BIT_NS);                       // let the power-on reset finish
    if (t.dut.uartTx != 1) {
        t.errors++;
        std::puts("FAIL: uartTx not idle high");
    }
    for (int i = 0; i < 4; i++) t.sendByte(sent[i]);
    t.delay(15 * BIT_NS);
    // then the same through the PMOD pins (as a Pico would drive them)
    for (int i = 4; i < 8; i++) t.sendByteOnPmod(sent[i]);
    t.delay(15 * BIT_NS);

    size_t gotCount = t.got.size();
    if (gotCount != 8) {
        t.errors++;
        std::printf("FAIL: echoed %zu bytes, want 8\n", gotCount);
    }
    for (size_t k = 0; k < gotCount && k < 8; k++) {
        if (t.got[k] != sent[k]) {
            t.errors++;
            std::printf("FAIL: byte %zu got %02x want %02x\n", k, t.got[k], sent[k]);
        }
    }
    if (t.dut.ledN != (~sent[7] & 0xF)) {
        t.errors++;
        std::printf("FAIL: leds %x\n", t.dut.ledN);
    }
    char pass[64];
    std::snprintf(pass, sizeof pass, "PASS: FpgaTop echo (%zu bytes)", gotCount);
    return t.finish(pass);
}
