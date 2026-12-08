// PioLoadCore end to end at real timing (27 MHz clock, 115200 baud), nothing
// but the serial lines: frames made by Tools/PioLoad.py and Tools/PioSpi.py
// (Build/Frames/*.hex) go in bit by bit on uartRx, and the acknowledgements and
// data frames coming out of uartTx are decoded here. The loaded SPI master
// programs run against two SpiSlaveModels (SpiSlaveModel.h) on the pads (PioPads, pulled down:
// MOSI 0, SCK 1, MISO 2).
//   data before any program         -> status 5 (engine not running)
//   load SpiCpha0, 4-byte transfer  -> mode 0, all bytes both ways
//   load SpiCpha1 over it, transfer -> mode 1
//   corrupted load frame            -> status 1, engine stopped, data refused
//   bad type / bad length           -> statuses 2 and 3
//   slow program, 8 words then 4    -> status 6 (TX FIFO full)
//   SpiCpha0 again                  -> works after all that
//
// C++ testbench for Verilator (top level PioLoadCoreDut). The frames are decoded from the raw
// response bytes here (magic, type, checksum), not with what HostLink.h does with them.
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "HostLink.h"
#include "SpiSlaveModel.h"
#include "VPioLoadCoreDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 3000000;
constexpr uint32_t SLAVE_TX  = 0x5AC30F81;  // what the SPI slave models send

class Bench : public HostLinkBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) {
        dut.rstN = 0;
    }

    // response byte i, or a value that is no byte when it never arrived
    uint32_t rawAt(size_t i) const { return i < raw.size() ? raw[i] : 0x100; }

    void waitRaw(size_t n) {
        for (int t = 0; raw.size() < rp + n && t < WAIT_CLOCKS; t++) clocks(1);
    }

    void expectFrameAck(uint32_t status, const std::string &name) {
        waitRaw(6);
        check((name + " ack magic").c_str(), rawAt(rp) << 8 | rawAt(rp + 1), 0xA55A);
        check((name + " ack type").c_str(), rawAt(rp + 2) << 8 | rawAt(rp + 3), 0x8101);
        check((name + " ack status").c_str(), rawAt(rp + 4), status);
        check((name + " ack checksum").c_str(), (rawAt(rp + 2) + rawAt(rp + 3) + rawAt(rp + 4) + rawAt(rp + 5)) & 0xFF, 0);
        rp += 6;
    }

    // the words of the data frames that follow, until `want` words are in
    std::vector<uint32_t> collectWords(size_t want, const std::string &name) {
        std::vector<uint32_t> words;
        while (words.size() < want) {
            waitRaw(4);
            if (raw.size() < rp + 4) {
                errors++;
                std::printf("FAIL %s: no data frame\n", name.c_str());
                break;
            }
            size_t n = raw[rp + 3];
            check((name + " data type").c_str(), raw[rp + 2], 0x82);
            waitRaw(5 + 4 * n);
            uint32_t s = 0;
            for (size_t i = 2; i < 4 + 4 * n + 1; i++) s += rawAt(rp + i);
            check((name + " data checksum").c_str(), s & 0xFF, 0);
            for (size_t k = 0; k < n; k++) {
                words.push_back(rawAt(rp + 7 + 4 * k) << 24 | rawAt(rp + 6 + 4 * k) << 16 | rawAt(rp + 5 + 4 * k) << 8 | rawAt(rp + 4 + 4 * k));
            }
            rp += 5 + 4 * n;
        }
        return words;
    }

    // send frames[slot]; the byte at corruptIdx (when >= 0) gets a flipped bit
    void sendFrame(size_t slot, int corruptIdx) {
        for (size_t i = 0; i < frames[slot].size(); i++) {
            uint8_t b = frames[slot][i];
            if (static_cast<int>(i) == corruptIdx) b ^= 0x40;
            sendUartByte(b);
        }
    }

    // four SPI bytes: send the data frame, expect ack 0, then the four words back
    void transfer(int mode, size_t slot, uint32_t txWord, const std::string &name) {
        csN = mode ? 1 : 2;
        sendFrame(slot, -1);
        expectFrameAck(0, name);
        std::vector<uint32_t> words = collectWords(4, name);
        clocks(40);
        csN = 3;
        for (size_t k = 0; k < 4; k++) {
            check((name + " miso byte").c_str(), k < words.size() ? words[k] : 0x100, (SLAVE_TX >> (24 - 8 * k)) & 0xFF);
        }
        check((name + " mosi bytes").c_str(), slave[mode].rx, txWord);
        check((name + " sck idle").c_str(), (dut.busValue >> 1) & 1, 0);
    }

    size_t rp = 0;                // how many of the bytes the FPGA sent (raw) are decoded

protected:
    // the two SPI slaves (CPHA 0 on csN[0], CPHA 1 on csN[1]); MISO comes from the selected one
    bool settle() override {
        HostLinkBench::settle();
        bool mosi = dut.busValue & 1, sck = (dut.busValue >> 1) & 1;
        bool m0   = slave[0].update(csN & 1, sck, mosi);
        bool m1   = slave[1].update((csN >> 1) & 1, sck, mosi);
        bool miso = (csN & 1) ? m1 : m0;
        return drive(dut.devOe, 4) | drive(dut.devOut, miso << 2);        // MISO is pad 2
    }

private:
    unsigned                csN = 3;     // the chip selects, active low
    spimodel::SpiSlaveModel slave[2] = {{0, SLAVE_TX}, {1, SLAVE_TX}};
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    // slot: 0 load SpiCpha0, 1 load SpiCpha1, 2 load slow SpiCpha0, 3..5 four-byte transfers, 6 eight words, 7 four words
    const char *files[8] = {"SpiCpha0", "SpiCpha1", "SpiSlow", "DataA", "DataB", "DataC", "DataEight", "DataFour"};
    for (size_t slot = 0; slot < 8; slot++) t.readFrameFile(slot, std::string("Build/Frames/") + files[slot] + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    t.check("frames read", t.frames[0].size() > 20 && t.frames[3].size() == 21 && t.frames[6].size() == 37, 1);
    t.check("uart idles high", t.dut.uartTx, 1);
    t.check("idle run", t.dut.run, 0);

    t.sendFrame(3, -1);  t.expectFrameAck(5, "no program");

    t.sendFrame(0, -1);  t.expectFrameAck(0, "load 0");
    t.check("load 0 run", t.dut.run, 1);
    t.transfer(0, 3, 0xA53CFF00, "mode0");

    t.sendFrame(1, -1);  t.expectFrameAck(0, "load 1");          // over the running program
    t.check("load 1 run", t.dut.run, 1);
    t.transfer(1, 4, 0x12345678, "mode1");

    t.sendFrame(0, static_cast<int>(t.frames[0].size()) - 3);  t.expectFrameAck(1, "corrupt load");
    t.check("corrupt run", t.dut.run, 0);
    t.sendFrame(3, -1);  t.expectFrameAck(5, "after corrupt");

    t.sendUartByte(0xA5);  t.sendUartByte(0x5A);  t.sendUartByte(0x7F);  t.expectFrameAck(2, "bad type");
    t.sendUartByte(0xA5);  t.sendUartByte(0x5A);  t.sendUartByte(0x02);  t.sendUartByte(0x09);
    t.expectFrameAck(3, "bad length");

    t.sendFrame(2, -1);  t.expectFrameAck(0, "load slow");       // 12000-clock bits: the FIFO stays full
    t.sendFrame(6, -1);  t.expectFrameAck(0, "eight words");
    t.sendFrame(7, -1);  t.expectFrameAck(6, "fifo full");

    t.sendFrame(0, -1);  t.expectFrameAck(0, "reload");
    t.transfer(0, 5, 0xDEADBEEF, "mode0 again");

    t.check("no stray response bytes", t.raw.size(), t.rp);
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioLoadCore testbench");
}
