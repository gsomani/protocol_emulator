// I2C through PioLoadCore at real timing (30 MHz core clock, the chip's baud): the I2c
// program and the transactions come from Tools/PioLoad.py and Tools/PioI2c.py
// (Build/Frames/I2c*.hex) and go in bit by bit on uartRx; the acknowledgements and
// RX data frames come out of uartTx. The pads are PioPads with inverted output
// enables on an open-drain bus (tri1 pull-ups) shared by two I2cSlaveModels:
// 0x50 plain, 0x51 stretching the clock.
//   write 0x50 [10 AB CD]       -> registers 0x10, 0x11 hold AB CD, every byte echoes
//   write 0x50 [10], repeated start, read 3 -> AB CD and the untouched register 0x12
//   probe 0x52 (nobody home)    -> the address byte echoes, then the program halts (NAK, IRQ 0);
//                                  the end marker that closes every transaction never arrives
//   load the program again      -> the bus is released and works again
//   write/read 0x51 [20 77], 2  -> the same with clock stretching
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include <cstdint>
#include <cstdio>
#include <string>

#include "HostLink.h"
#include "I2cSlaveModel.h"
#include "VPioLoadCoreDut.h"

namespace {


class Bench : public LoadCoreBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : LoadCoreBench(argc, argv, 4000000) {}

    // the next RX word, low byte
    uint32_t nextByte(const std::string &name) {
        uint32_t w = nextWord();
        if (gaveUp) return 0x100;
        check((name + " word high bits").c_str(), w >> 8, 0);
        return w & 0xFF;
    }

    void expectByte(uint32_t want, const std::string &name) { check(name.c_str(), nextByte(name), want); }

    void busIdle(const std::string &name) {
        clocks(20);
        check((name + " SDA released").c_str(), dut.busValue & 1, 1);
        check((name + " SCL released").c_str(), (dut.busValue >> 1) & 1, 1);
    }


    // the two slaves on the bus: 0x50 plain, 0x51 stretching the clock
    i2cmodel::I2cSlaveModel slaveA{0x50, 0, waker()};
    i2cmodel::I2cSlaveModel slaveB{0x51, 4000, waker()};

protected:
    bool settle() override {
        LoadCoreBench::settle();
        bool sda = dut.busValue & 1, scl = (dut.busValue >> 1) & 1;
        slaveA.update(nowNs(), sda, scl);
        slaveB.update(nowNs(), sda, scl);
        return drive(dut.devOe, (slaveA.sdaLow || slaveB.sdaLow) | (slaveA.sclLow || slaveB.sclLow) << 1);      // open drain: devOut stays 0
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    const char *files[13] = {"I2cLoad", "I2cW50_0", "I2cW50_1", "I2cR50_0", "I2cR50_1", "I2cR50_2", "I2cP52_0",
                             "I2cP52_1", "I2cW51_0", "I2cW51_1", "I2cR51_0", "I2cR51_1", "I2cR51_2"};
    t.loadFrames({files, files + 13});
    t.releaseReset();
    // every file holds whole frames (where the frames are shorter than a transaction's chunk, a chunk is several frames), the
    // first one the 86-byte load frame
    bool whole = t.frames[0].size() == 86;
    for (int k = 1; k < 13; k++) whole = whole && !t.frames[k].empty() && t.frameLengths(k) != std::vector<size_t>{0};
    t.check("frames read", whole, 1);
    t.check("idle bus", t.dut.busValue, 3);

    t.sendSlot(0, "load");
    t.check("run", t.dut.run, 1);
    t.check("oe invert", t.dut.padOeInvertOut, 3);
    t.busIdle("after load");

    // write 0x50: [10 AB CD]
    t.sendSlot(1, "w50 a");  t.sendSlot(2, "w50 b");
    t.expectByte(0xA0, "w50 addr echo");  t.expectByte(0x10, "w50 reg echo");
    t.expectByte(0xAB, "w50 data1 echo");  t.expectByte(0xCD, "w50 data2 echo");  t.expectByte(0x00, "w50 end marker");
    t.busIdle("after w50");
    t.check("reg 10", t.slaveA.mem[16], 0xAB);  t.check("reg 11", t.slaveA.mem[17], 0xCD);
    t.check("reg 12 untouched", t.slaveA.mem[18], 0x81);
    t.check("slave A starts", t.slaveA.startCount, 1);  t.check("slave A stops", t.slaveA.stopCount, 1);

    // write the pointer, repeated start, read 3
    t.sendSlot(3, "r50 a");  t.sendSlot(4, "r50 b");  t.sendSlot(5, "r50 c");
    t.expectByte(0xA0, "r50 addr echo");  t.expectByte(0x10, "r50 reg echo");
    t.expectByte(0xA1, "r50 read addr echo");
    t.expectByte(0xAB, "r50 byte 0");  t.expectByte(0xCD, "r50 byte 1");  t.expectByte(0x81, "r50 byte 2");
    t.expectByte(0x00, "r50 end marker");
    t.busIdle("after r50");
    t.check("slave A repeated start", t.slaveA.repStartCount, 1);
    t.check("slave A stops 2", t.slaveA.stopCount, 2);
    t.check("slave A master NAK ends the read", t.slaveA.nakCount, 1);

    // nobody at 0x52: the address byte echoes, the program halts on the NAK and the end marker never comes
    if (t.frameLengths(6).size() > 1) {
        // a chunk is several frames, so the TX FIFO is shorter than a chunk (on the ASIC its depth is the frame size): it still
        // holds the rest of the first chunk, which the halted engine never takes, and the second chunk is refused (status 6,
        // TX FIFO full): the host learns that the engine has stopped
        t.sendSlot(6, "p52 a");  t.sendFrame(7);  t.expectAck(6, "p52 b refused");
    } else {
        t.sendSlot(6, "p52 a");  t.sendSlot(7, "p52 b");
    }
    t.expectByte(0xA4, "p52 addr echo");
    t.markConsumed();
    t.clocks(400000);
    t.check("p52 no more words", t.strayBytes(), 0);
    t.check("p52 engine halted, no stop sent", t.slaveA.stopCount, 2);
    t.check("p52 still running", t.dut.run, 1);
    t.check("p52 SCL held low", (t.dut.busValue >> 1) & 1, 0);

    // load again: both lines are released, the program works again
    t.sendSlot(0, "reload");
    t.busIdle("after reload");

    // 0x51 stretches the clock after every byte
    t.sendSlot(8, "w51 a");  t.sendSlot(9, "w51 b");
    t.expectByte(0xA2, "w51 addr echo");  t.expectByte(0x20, "w51 reg echo");  t.expectByte(0x77, "w51 data echo");  t.expectByte(0x00, "w51 end marker");
    t.busIdle("after w51");
    t.check("slave B reg 20", t.slaveB.mem[32], 0x77);

    t.sendSlot(10, "r51 a");  t.sendSlot(11, "r51 b");  t.sendSlot(12, "r51 c");
    t.expectByte(0xA2, "r51 addr echo");  t.expectByte(0x20, "r51 reg echo");
    t.expectByte(0xA3, "r51 read addr echo");
    t.expectByte(0x77, "r51 byte 0");  t.expectByte(0xEA, "r51 byte 1");  t.expectByte(0x00, "r51 end marker");
    t.busIdle("after r51");
    t.markConsumed();

    // bus timing: the delay of 7 on start / stop instructions holds each state 8 PIO cycles (0.59 us here)
    t.check("start hold A >= 500 ns", t.slaveA.minStartHold >= 500.0, 1);
    t.check("stop setup A >= 500 ns", t.slaveA.minStopSetup >= 500.0, 1);
    t.check("start hold B >= 500 ns", t.slaveB.minStartHold >= 500.0, 1);
    t.check("stop setup B >= 500 ns", t.slaveB.minStopSetup >= 500.0, 1);

    t.checkLinkQuiet();

    return t.finish("PASS: PioI2c testbench");
}
