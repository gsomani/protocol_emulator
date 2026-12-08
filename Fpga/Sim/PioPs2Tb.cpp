// PS/2 host through PioLoadCore at real timing (27 MHz clock, 115200 baud): the Ps2
// program and the bytes to send come from Tools/PioLoad.py and Tools/PioPs2.py
// (Build/Frames/Ps2*.hex) and go in bit by bit on uartRx; acknowledgements and RX data
// frames come out of uartTx. CLK and DATA are PioPads with inverted output enables on
// an open-drain bus (tri1 pull-ups) shared with a Ps2DeviceModel keyboard.
//   load                  -> both lines released and idle
//   send FF               -> the host's clock inhibit, start bit, 8 data bits, parity and stop bit
//                            arrive intact and are acknowledged; the keyboard answers FA AA
//   send ED, then 02      -> FA, FA (the keyboard's LED command takes a second byte)
//   send EE               -> EE
//   send F2               -> FA AB 83
//   send F4               -> FA, then the scan codes 1C F0 1C E0 75 E0 F0 75
//   send 55 with bad parity -> FE (the keyboard asks for a resend)
// Every word from the engine is a device frame (bits 31:21) or the 0xFFFFFFFF marker
// that closes a send; frames are checked for start, parity and stop bits.
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include <cstdint>
#include <cstdio>
#include <string>

#include "HostLink.h"
#include "Ps2DeviceModel.h"
#include "VPioLoadCoreDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 4000000;

class Bench : public HostLinkBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) { dut.rstN = 0; }

    // the marker that ends a send
    void expectDone(const std::string &name) { check((name + " send done").c_str(), nextWord(), 0xFFFFFFFF); }

    // a frame from the keyboard: start 0, data, odd parity, stop 1 in bits 31:21
    void expectKey(uint32_t want, const std::string &name) {
        uint32_t word  = nextWord();
        uint32_t fbits = (word >> 21) & 0x7FF;
        check((name + " start bit").c_str(), fbits & 1, 0);
        check((name + " byte").c_str(), (fbits >> 1) & 0xFF, want);
        check((name + " parity").c_str(), __builtin_parity((fbits >> 1) & 0x1FF), 1);     // data + parity bit: odd number of ones
        check((name + " stop bit").c_str(), (fbits >> 10) & 1, 1);
        check((name + " low bits clear").c_str(), word & 0x1FFFFF, 0);
    }

    void busIdle(const std::string &name) {
        clocks(20);
        check((name + " CLK released").c_str(), dut.busValue & 1, 1);
        check((name + " DATA released").c_str(), (dut.busValue >> 1) & 1, 1);
    }


    ps2model::Ps2DeviceModel keyboard{waker()};       // the keyboard on the bus

protected:
    bool settle() override {
        HostLinkBench::settle();
        keyboard.update(nowNs(), dut.busValue & 1, (dut.busValue >> 1) & 1);
        return drive(dut.devOe, keyboard.clkLow | keyboard.dataLow << 1);      // open drain: devOut stays 0
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    const char *files[8] = {"Ps2Load", "Ps2Tx_FF", "Ps2Tx_ED", "Ps2Tx_02", "Ps2Tx_EE", "Ps2Tx_F2", "Ps2Tx_F4", "Ps2Tx_55Bad"};
    for (size_t slot = 0; slot < 8; slot++) t.readFrameFile(slot, std::string("Build/Frames/") + files[slot] + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    t.check("frames read", t.frames[0].size() > 60 && t.frames[1].size() == 9 && t.frames[7].size() == 9, 1);
    t.check("idle bus", t.dut.busValue, 3);

    t.sendSlot(0, "load");
    t.check("run", t.dut.run, 1);
    t.check("oe invert", t.dut.padOeInvertOut, 3);
    t.busIdle("after load");

    // reset: FF -> FA AA
    t.sendSlot(1, "ff");
    t.expectDone("ff");
    t.expectKey(0xFA, "ff ack");  t.expectKey(0xAA, "ff self-test");
    t.check("keyboard got FF", t.keyboard.rxBytes[0], 0xFF);
    t.check("keyboard parity errors", t.keyboard.parityErrCount, 0);
    t.busIdle("after ff");

    // set LEDs: ED -> FA, 02 -> FA
    t.sendSlot(2, "ed");
    t.expectDone("ed");  t.expectKey(0xFA, "ed ack");
    t.sendSlot(3, "led byte");
    t.expectDone("led byte");  t.expectKey(0xFA, "led ack");
    t.check("keyboard got ED", t.keyboard.rxBytes[1], 0xED);
    t.check("keyboard got 02", t.keyboard.rxBytes[2], 0x02);

    // echo
    t.sendSlot(4, "ee");
    t.expectDone("ee");  t.expectKey(0xEE, "echo");

    // identify
    t.sendSlot(5, "f2");
    t.expectDone("f2");  t.expectKey(0xFA, "id ack");  t.expectKey(0xAB, "id 1");  t.expectKey(0x83, "id 2");

    // enable reporting: FA, then scan codes
    t.sendSlot(6, "f4");
    t.expectDone("f4");  t.expectKey(0xFA, "enable ack");
    t.expectKey(0x1C, "key A make");  t.expectKey(0xF0, "break prefix");  t.expectKey(0x1C, "key A break");
    t.expectKey(0xE0, "ext prefix");  t.expectKey(0x75, "up make");
    t.expectKey(0xE0, "ext prefix 2");  t.expectKey(0xF0, "break prefix 2");  t.expectKey(0x75, "up break");
    t.busIdle("after f4");

    // wrong parity: the keyboard asks for a resend
    t.sendSlot(7, "bad parity");
    t.expectDone("bad parity");  t.expectKey(0xFE, "resend request");
    t.check("keyboard counted the parity error", t.keyboard.parityErrCount, 1);
    t.check("keyboard got 55", t.keyboard.rxBytes[6], 0x55);
    t.busIdle("after bad parity");
    t.markConsumed();

    // timing the keyboard measured
    t.check("clock inhibit >= 100 us", t.keyboard.minInhibitNs >= 100000.0, 1);

    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("keyboard received 7 bytes", t.keyboard.rxCount, 7);
    t.check("no clock glitch: one inhibit per byte sent", t.keyboard.inhibitCount, 7);     // none while loading
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioPs2 testbench");
}
