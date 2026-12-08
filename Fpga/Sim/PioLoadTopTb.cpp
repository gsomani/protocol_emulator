// The board top level PioLoadTop with a MOSI -> MISO jumper (the hardware T4
// loopback): load SpiCpha0 over the serial line, send eight bytes, and they come
// back unchanged through the SPI pins. Also checks the pad cells (a released
// pin floats high through the pull-up) and the status LEDs.
//
// C++ testbench for Verilator (top level PioLoadTopDut).
#include <cstdint>

#include "HostLink.h"
#include "VPioLoadTopDut.h"

namespace {

class Bench : public HostLinkBench<VPioLoadTopDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, CLK_27MHZ_HALF_NS, 2e9, UART_BIT_NS, 3000000) {
        dut.keyRstN = 0;
    }

    uint32_t led(int n) const { return (dut.ledN >> n) & 1; }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.loadFrames({"SpiCpha0", "DataEight", "DataDeep"});
    enum { LOAD, EIGHT, DEEP };

    t.clocks(5);
    t.dut.keyRstN = 1;
    t.clocks(40);
    t.check("led run off", t.led(0), 1);
    t.check("released pin floats high", t.dut.pad3, 1);

    t.sendFrame(LOAD);
    t.expectAck(0, "load");
    t.check("led run on", t.led(0), 0);
    t.check("led rejected off", t.led(1), 1);
    t.check("led activity on", t.led(3), 0);

    // the eight words come back in one or more frames after the ack
    t.sendFrame(EIGHT);
    t.expectAck(0, "data");
    for (uint32_t k = 0; k < 8; k++) t.check("loopback word", t.nextWord(), k + 1);

    // the largest data frame, 64 words, twice: all of them come back in order, in frames of up to 64 words
    for (int round = 0; round < 2; round++) {
        t.sendFrame(DEEP);
        t.expectAck(0, "deep");
        for (uint32_t k = 0; k < 64; k++) t.check("deep loopback word", t.nextWord(), k + 1);
    }

    // a corrupted frame lights the rejected LED until the next good load
    t.sendFrame(LOAD, static_cast<int>(t.frames[LOAD].size()) - 2, 0x08);
    t.expectAck(1, "corrupt load");
    t.clocks(200);
    t.check("led rejected on", t.led(1), 0);
    t.check("led run off after reject", t.led(0), 1);
    t.sendFrame(LOAD);
    t.expectAck(0, "reload");
    t.clocks(400);
    t.check("led rejected cleared", t.led(1), 1);
    t.check("led run back", t.led(0), 0);
    t.check("led uart error off", t.led(2), 1);
    t.check("no stray response bytes", t.raw.size(), t.decodedBytes());

    return t.finish("PASS: PioLoadTop testbench");
}
