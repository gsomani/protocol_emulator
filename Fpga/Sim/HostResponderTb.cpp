// HostResponder with a stub RX FIFO and an always-ready (or throttled) byte sink. Checks
// the exact bytes of acknowledgements and RX data frames, the checksum, that words are
// popped in order, acknowledgement priority over data, the cap on words per frame, and
// the engine tag of engine 1 (types 91 and 92) and the alternation of data frames between the engines, that a slow transmitter (txReady low most of the time) does not corrupt anything.
//
// C++ testbench for Verilator (top level HostResponderDut).
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "ClockBench.h"
#include "VHostResponderDut.h"

namespace {

constexpr double HALF_CLK_NS = 5.0;
constexpr double TIMEOUT_NS  = 5000000.0;

class Bench : public ClockBench<VHostResponderDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.rstN      = 0;
        dut.ackValid  = 0;
        dut.ackStatus = 0;
        dut.slow      = 0;
        dut.ackEngine = 0;
        dut.tail      = 0;
        dut.tail1     = 0;
        for (int i = 0; i < 16; i++) { dut.fifoMem[i] = 0; dut.fifoMem1[i] = 0; }
    }

    void push(uint32_t w) {
        dut.fifoMem[tail % 16] = w;
        tail++;
        dut.tail = tail;
    }

    void push1(uint32_t w) {
        dut.fifoMem1[tail1 % 16] = w;
        tail1++;
        dut.tail1 = tail1;
    }

    void ack(uint8_t st, int engine = 0) {
        dut.ackStatus = st;
        dut.ackEngine = engine;
        dut.ackValid  = 1;
        clocks(1);
        dut.ackValid = 0;
    }

    // byte i of everything taken so far (a value that is no byte beyond the end)
    uint32_t at(size_t i) const { return i < out.size() ? out[i] : 0x100; }

    // the bytes first+2 .. last (type to checksum) add up to 0
    void checkSum(size_t first, size_t last, const std::string &name) {
        uint8_t s = 0;
        for (size_t i = first + 2; i <= last; i++) s = static_cast<uint8_t>(s + at(i));
        check((name + " checksum").c_str(), s, 0);
    }

    std::vector<uint8_t> out;     // every byte the sink took

private:
    uint32_t tail = 0, tail1 = 0;

protected:
    void beforeRisingEdge() override {
        if (dut.outTaken) out.push_back(dut.outData);
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(5);
    t.dut.rstN = 1;
    t.clocks(5);

    // acknowledgement, status 0 and status 6
    size_t base = t.out.size();
    t.ack(0);  t.clocks(30);
    t.check("ack length", t.out.size() - base, 6);
    t.check("ack b0", t.at(base), 0xA5);  t.check("ack b1", t.at(base + 1), 0x5A);
    t.check("ack type", t.at(base + 2), 0x81);  t.check("ack len", t.at(base + 3), 0x01);
    t.check("ack status", t.at(base + 4), 0);  t.check("ack cs", t.at(base + 5), 0x7E);
    t.checkSum(base, base + 5, "ack0");
    base = t.out.size();
    t.ack(6);  t.clocks(30);
    t.check("ack6 status", t.at(base + 4), 6);  t.check("ack6 cs", t.at(base + 5), 0x78);
    t.checkSum(base, base + 5, "ack6");

    // two words: one frame of n = 2
    base = t.out.size();
    t.push(0x11223344);  t.push(0x55667788);
    t.clocks(60);
    t.check("data length", t.out.size() - base, 4 + 8 + 1);
    t.check("data type", t.at(base + 2), 0x82);  t.check("data n", t.at(base + 3), 2);
    t.check("word0 b0", t.at(base + 4), 0x44);  t.check("word0 b3", t.at(base + 7), 0x11);
    t.check("word1 b0", t.at(base + 8), 0x88);  t.check("word1 b3", t.at(base + 11), 0x55);
    t.checkSum(base, base + 12, "data2");
    t.check("fifo drained", t.dut.level, 0);

    // six words: capped at 4 per frame, so two frames (4 + 2)
    base = t.out.size();
    for (uint32_t k = 0; k < 6; k++) t.push(0xF0000000 + k);
    t.clocks(150);
    t.check("capped length", t.out.size() - base, (4 + 16 + 1) + (4 + 8 + 1));
    t.check("first frame n", t.at(base + 3), 4);
    t.check("second frame n", t.at(base + 21 + 3), 2);
    t.check("word 3", t.at(base + 4 + 12), 0x03);  t.check("word 3 top", t.at(base + 4 + 15), 0xF0);
    t.check("word 4", t.at(base + 21 + 4), 0x04);
    t.checkSum(base, base + 20, "frame A");  t.checkSum(base + 21, base + 33, "frame B");
    t.check("capped drained", t.dut.level, 0);

    // acknowledgement goes before data that is already waiting
    base = t.out.size();
    t.push(0xCAFEBABE);  t.ack(2);
    t.clocks(80);
    t.check("ack first type", t.at(base + 2), 0x81);  t.check("ack first status", t.at(base + 4), 2);
    t.check("then data type", t.at(base + 6 + 2), 0x82);  t.check("then data word", t.at(base + 6 + 4), 0xBE);

    // slow transmitter: same bytes, nothing lost or reordered
    t.dut.slow = 1;
    base = t.out.size();
    t.push(0x01020304);  t.push(0x05060708);  t.ack(5);
    t.clocks(1500);
    t.check("slow length", t.out.size() - base, 6 + 4 + 8 + 1);
    t.check("slow ack status", t.at(base + 4), 5);
    t.check("slow data n", t.at(base + 6 + 3), 2);
    t.check("slow word0", t.at(base + 6 + 4), 0x04);  t.check("slow word1", t.at(base + 6 + 11), 0x05);
    t.checkSum(base + 6, base + 18, "slow data");
    t.dut.slow = 0;

    // engine 1: its own type bytes and checksums
    base = t.out.size();
    t.ack(0, 1);  t.clocks(30);
    t.check("ack1 type", t.at(base + 2), 0x91);  t.check("ack1 status", t.at(base + 4), 0);  t.check("ack1 cs", t.at(base + 5), 0x6E);
    t.checkSum(base, base + 5, "ack1");
    base = t.out.size();
    t.push1(0xA1B2C3D4);  t.push1(0x0000FFFF);
    t.clocks(60);
    t.check("data1 length", t.out.size() - base, 4 + 8 + 1);
    t.check("data1 type", t.at(base + 2), 0x92);  t.check("data1 n", t.at(base + 3), 2);
    t.check("data1 word0 b0", t.at(base + 4), 0xD4);  t.check("data1 word0 b3", t.at(base + 7), 0xA1);
    t.checkSum(base, base + 12, "data1");
    t.check("fifo1 drained", t.dut.level1, 0);
    t.check("fifo0 untouched", t.dut.level, 0);

    // both engines have words: the frames alternate, and each pops its own FIFO
    base = t.out.size();
    t.dut.slow = 1;                           // keep the first frame busy while the other FIFO fills
    for (uint32_t k = 0; k < 3; k++) { t.push(0x10 + k); t.push1(0x20 + k); }
    t.clocks(3000);
    t.dut.slow = 0;
    t.check("both length", t.out.size() - base, 2 * (4 + 12 + 1));
    t.check("first is one engine", t.at(base + 2) == 0x82 || t.at(base + 2) == 0x92, 1);
    t.check("second is the other", t.at(base + 17 + 2) != t.at(base + 2) && (t.at(base + 17 + 2) == 0x82 || t.at(base + 17 + 2) == 0x92), 1);
    const size_t zero = t.at(base + 2) == 0x82 ? base : base + 17, one = t.at(base + 2) == 0x82 ? base + 17 : base;
    t.check("engine 0 words", t.at(zero + 4) | t.at(zero + 8) << 8 | t.at(zero + 12) << 16, 0x10 | 0x11 << 8 | 0x12 << 16);
    t.check("engine 1 words", t.at(one + 4) | t.at(one + 8) << 8 | t.at(one + 12) << 16, 0x20 | 0x21 << 8 | 0x22 << 16);
    t.checkSum(base, base + 16, "frame 1st");  t.checkSum(base + 17, base + 33, "frame 2nd");

    return t.finish("PASS: HostResponder testbench");
}
