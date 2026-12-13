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
//   bad type / bad length           -> statuses 2 and 3 (an IRQ frame of two words too)
//   slow program, 8 words then 4    -> status 6 (TX FIFO full); built for the ASIC (PioLoadAsicTb, 64-word FIFO): 64 words, then 4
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

constexpr uint32_t SLAVE_TX  = 0x5AC30F81;  // what the SPI slave models send

class Bench : public LoadCoreBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : LoadCoreBench(argc, argv, 3000000) {}

    // four SPI bytes: send the data frame, expect ack 0, then the four words back
    void transfer(int mode, size_t slot, uint32_t txWord, const std::string &name) {
        csN = mode ? 1 : 2;
        sendFrame(slot);
        expectAck(0, name);
        uint32_t words[4];
        for (uint32_t &w : words) w = nextWord();
        clocks(40);
        csN = 3;
        for (size_t k = 0; k < 4; k++) check((name + " miso byte").c_str(), words[k], (SLAVE_TX >> (24 - 8 * k)) & 0xFF);
        check((name + " mosi bytes").c_str(), slave[mode].rx, txWord);
        check((name + " sck idle").c_str(), (dut.busValue >> 1) & 1, 0);
    }

    // take the RX words received so far and not read (the slow program's, on the ASIC's timing); returns how many
    size_t dropWords() {
        size_t n = pendingWords();
        for (size_t k = 0; k < n; k++) nextWord();
        return n;
    }

protected:
    // the two SPI slaves (CPHA 0 on csN[0], CPHA 1 on csN[1]); MISO comes from the selected one
    bool settle() override {
        LoadCoreBench::settle();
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

#ifdef ASIC_TARGET
    // slot: 0 load SpiCpha0, 1 load SpiCpha1, 2 load slow SpiCpha0, 3..5 four-byte transfers, 6 the longest frame the ASIC
    // takes (ASIC_FRAME_WORDS, its MAX_FRAME_WORDS; as deep as its TX FIFO), 7 four words
    constexpr int MAX_WORDS = ASIC_FRAME_WORDS;
    static_assert(ASIC_FIFO_DEPTH == ASIC_FRAME_WORDS, "the fifo-full check below fills the TX FIFO with one longest frame");
    const char *files[8] = {"SpiCpha0", "SpiCpha1", "SpiSlow", "DataA", "DataB", "DataC", "DataFull", "DataFour"};
#else
    // slot: 0 load SpiCpha0, 1 load SpiCpha1, 2 load slow SpiCpha0, 3..5 four-byte transfers, 6 eight words (this build's
    // longest frame and FIFO), 7 four words
    constexpr int MAX_WORDS = 8;
    const char *files[8] = {"SpiCpha0", "SpiCpha1", "SpiSlow", "DataA", "DataB", "DataC", "DataEight", "DataFour"};
#endif
    t.loadFrames({files, files + 8});
    t.releaseReset();
    t.check("frames read", t.frames[0].size() > 20 && t.frames[3].size() == 21 && t.frames[6].size() == 5 + 4 * MAX_WORDS, 1);
    t.check("uart idles high", t.dut.uartTx, 1);
    t.check("idle run", t.dut.run, 0);

    t.sendFrame(3);  t.expectAck(5, "no program");

    t.sendFrame(0);  t.expectAck(0, "load 0");
    t.check("load 0 run", t.dut.run, 1);
    t.transfer(0, 3, 0xA53CFF00, "mode0");

    t.sendFrame(1);  t.expectAck(0, "load 1");          // over the running program
    t.check("load 1 run", t.dut.run, 1);
    t.transfer(1, 4, 0x12345678, "mode1");

    t.sendFrame(0, static_cast<int>(t.frames[0].size()) - 3);  t.expectAck(1, "corrupt load");
    t.check("corrupt run", t.dut.run, 0);
    t.sendFrame(3);  t.expectAck(5, "after corrupt");

    t.sendUartByte(0xA5);  t.sendUartByte(0x5A);  t.sendUartByte(0x7F);  t.expectAck(2, "bad type");
    t.sendUartByte(0xA5);  t.sendUartByte(0x5A);  t.sendUartByte(0x02);  t.sendUartByte(MAX_WORDS + 1);     // one word too many
    t.expectAck(3, "bad length");
    t.sendUartByte(0xA5);  t.sendUartByte(0x5A);  t.sendUartByte(0x03);  t.sendUartByte(0x02);
    t.expectAck(3, "IRQ frame of two words");

    t.sendFrame(2);  t.expectAck(0, "load slow");       // 12000-clock bits: the FIFO stays full
    // the longest frame fills the FIFO (the engine takes the first word into its OSR), and 4 more words do not fit
    t.sendFrame(6);  t.expectAck(0, "longest frame");
    t.sendFrame(7);  t.expectAck(6, "fifo full");

    t.sendFrame(0);  t.expectAck(0, "reload");
    t.dropWords();      // what the slow program read (nobody selected) before the reload: one word a byte it sent
    t.transfer(0, 5, 0xDEADBEEF, "mode0 again");

    t.check("no stray response bytes", t.raw.size(), t.decodedBytes());
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioLoadCore testbench");
}
