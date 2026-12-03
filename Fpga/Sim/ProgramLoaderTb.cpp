// FrameParser + ProgramLoader + PioConfigRegs + PioProgramRam, fed bytes directly (no
// UART), with frames built by hand (FrameBuild.h). Checks: a good load frame (config
// registers, instruction words, run), reload while running, bad checksum, bad type, bad
// length (more than the 64 words of the program memory), truncated frame and timeout, noise and a stray magic byte before a frame,
// programs of 32 and of 64 words (the whole memory, read back from the upper half too), a wrap point above 31, the relativeJumps bit
// (config byte 2, bit 5), and the CRC settings and the two bits of statusSel in the 43 configuration bytes. Status codes are checked too.
//
// C++ testbench for Verilator (top level ProgramLoaderDut).
#include <cstdint>
#include <cstdio>
#include <string>

#include "ClockBench.h"
#include "FrameBuild.h"
#include "VProgramLoaderDut.h"

namespace {

constexpr double HALF_CLK_NS = 5.0;
constexpr double TIMEOUT_NS  = 5000000.0;

class Bench : public ClockBench<VProgramLoaderDut> {
public:
    Bench(int argc, char **argv) : ClockBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS) {
        dut.rstN      = 0;
        dut.byteValid = 0;
        dut.byteData  = 0;
        dut.rdAddr    = 0;
    }

    // one byte, then gap idle clocks
    void sendOne(uint8_t b, int gap) {
        dut.byteData  = b;
        dut.byteValid = 1;
        clocks(1);
        dut.byteValid = 0;
        clocks(gap);
    }

    void sendRange(int first, int last) {
        for (int i = first; i <= last; i++) sendOne(fb.frame[i], 3);
    }

    void sendFrame() {
        sendRange(0, fb.frameBytes() - 1);
        clocks(5);
    }

    void checkLoaded(int nWords, const std::string &name) {
        auto c = [&](const char *what, uint32_t got, uint32_t want) { check((name + " " + what).c_str(), got, want); };
        c("run", dut.run, 1);
        c("wrapBottom", dut.wrapBottom, 3);          c("wrapTop", dut.wrapTop, expectWrapTop);
        c("relativeJumps", dut.relativeJumps, expectRelative);
        c("sideSetCount", dut.sideSetCount, 3);
        c("sideSetOpt", dut.sideSetOpt, 1);          c("sideSetPindirs", dut.sideSetPindirs, 1);
        c("clkDivInt", dut.clkDivInt, 0x1234);       c("clkDivFrac", dut.clkDivFrac, 0x56);
        c("inBase", dut.inBase, 7);                  c("outBase", dut.outBase, 8);
        c("outCount", dut.outCount, 31);             c("setBase", dut.setBase, 10);
        c("setCount", dut.setCount, 5);              c("sideBase", dut.sideBase, 12);
        c("jmpPin", dut.jmpPin, 13);
        c("inShiftRight", dut.inShiftRight, 0);      c("outShiftRight", dut.outShiftRight, 1);
        c("autoPush", dut.autoPush, 0);              c("autoPull", dut.autoPull, 1);
        c("pushThresh", dut.pushThresh, 17);         c("pullThresh", dut.pullThresh, 18);
        c("pinsOutInit", dut.pinsOutInit, 0x44332211);
        c("pinsDirInit", dut.pinsDirInit, 0x88776655);
        c("statusSel", dut.statusSel, expectStatusSel);   c("statusN", dut.statusN, 10);
        c("padOeInvert", dut.padOeInvert, 0x13);
        c("crcReflected", dut.crcReflected, 1);
        c("crcFeedIn", dut.crcFeedIn, 1);            c("crcFeedOut", dut.crcFeedOut, 1);
        c("crcPoly", dut.crcPoly, 0xA001);           c("crcInit", dut.crcInit, 0xFFFF);
        c("crcXorOut", dut.crcXorOut, 0x12345678);   c("crcResidue", dut.crcResidue, 0xF0DEBC9A);
        for (int i = 0; i < nWords; i++) {
            dut.rdAddr = i;
            delay(1);
            c("word", dut.rdData, FrameBuild::wordOf(i));
        }
    }

    FrameBuild fb;
    uint32_t expectStatusSel = 1;        // byte 24 bit 0 is statusSel[0], bit 5 is statusSel[1]
    uint32_t expectWrapTop = 9, expectRelative = 0;      // what the frame under test carries in config bytes 1 and 2 (bit 5)
    int okCount = 0, errCount = 0;
    uint32_t lastStatus = 0;

protected:
    void beforeRisingEdge() override {
        if (dut.loadOk) okCount++;
        if (dut.endBad) {
            errCount++;
            lastStatus = dut.status;
        }
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.clocks(5);
    t.dut.rstN = 1;
    t.clocks(5);
    t.check("run after reset", t.dut.run, 0);

    t.fb.good(3);  t.sendFrame();
    t.checkLoaded(3, "good");
    t.check("good ok count", t.okCount, 1);  t.check("good error count", t.errCount, 0);

    // a load frame stops the engine as soon as its type arrives; it restarts when the frame is good
    t.fb.good(5);
    t.sendRange(0, 3);  t.clocks(2);
    t.check("run drops at load start", t.dut.run, 0);
    t.sendRange(4, t.fb.frameBytes() - 1);  t.clocks(5);
    t.checkLoaded(5, "reload");
    t.check("reload ok count", t.okCount, 2);

    // bad checksum (status 1): engine stays stopped
    t.fb.good(3);  t.fb.frame.back() ^= 0x01;
    t.sendFrame();
    t.check("bad checksum run", t.dut.run, 0);  t.check("bad checksum errors", t.errCount, 1);
    t.check("bad checksum status", t.lastStatus, 1);  t.check("bad checksum ok count", t.okCount, 2);

    // bad type (status 2), then a good frame recovers
    t.fb.buildFrame(0x7F, 3, 3);  t.sendFrame();
    t.check("bad type errors", t.errCount, 2);  t.check("bad type status", t.lastStatus, 2);
    t.fb.good(3);  t.sendFrame();
    t.checkLoaded(3, "after bad type");

    // bad lengths (status 3); the load type already stopped the engine
    t.fb.buildFrame(0x01, 0, 0);   t.sendRange(0, 3);  t.clocks(5);
    t.check("zero length status", t.lastStatus, 3);  t.check("zero length run", t.dut.run, 0);
    t.fb.buildFrame(0x01, 65, 3);  t.sendRange(0, 3);  t.clocks(5);       // one more than the program memory holds
    t.check("bad length errors", t.errCount, 4);  t.check("long length status", t.lastStatus, 3);
    t.fb.good(3);  t.sendFrame();
    t.checkLoaded(3, "after bad length");

    // truncated frame: times out (status 4), engine stays stopped
    t.fb.good(3);  t.sendRange(0, 19);  t.clocks(260);
    t.check("timeout run", t.dut.run, 0);  t.check("timeout errors", t.errCount, 5);  t.check("timeout status", t.lastStatus, 4);
    t.fb.good(3);  t.sendFrame();
    t.checkLoaded(3, "after timeout");

    // noise and a stray magic byte before a frame are ignored
    int err0 = t.errCount;
    t.sendOne(0x00, 3);
    t.sendOne(0xFF, 3);
    t.sendOne(0xA5, 260);       // stray, times out quietly
    t.sendOne(0xA5, 3);         // A5 A5 5A resyncs
    t.fb.good(4);  t.sendFrame();
    t.checkLoaded(4, "after noise");
    t.check("noise errors", t.errCount, err0);

    t.fb.good(32);  t.sendFrame();
    t.checkLoaded(32, "32 words");

    // the whole program memory: 64 words (the upper half is only reachable with the wider program counter)
    t.fb.good(64);  t.sendFrame();
    t.checkLoaded(64, "64 words");
    t.check("64 words: no errors", t.errCount, err0 + 0);

    // a wrap point above 31, and relative jumps switched on by config byte 2, bit 5
    t.fb.good(40);  t.fb.frame[4 + 1] = 37;  t.fb.frame[4 + 2] |= 0x20;  t.fb.sealFrame();  t.sendFrame();
    t.expectWrapTop = 37;  t.expectRelative = 1;
    t.checkLoaded(40, "wrap 37, relative");
    // a frame without the bit turns it off again
    t.fb.good(3);  t.sendFrame();
    t.expectWrapTop = 9;  t.expectRelative = 0;
    t.checkLoaded(3, "relative off again");
    // statusSel is two bits: byte 24 bit 5 is the upper one (the CRC-good status): 0x15 -> 1, 0x35 -> 3, 0x34 -> 2
    t.fb.good(3);  t.fb.frame[4 + 24] = 0x34;  t.fb.sealFrame();  t.sendFrame();
    t.expectStatusSel = 2;
    t.checkLoaded(3, "statusSel 2");
    t.fb.good(3);  t.fb.frame[4 + 24] = 0x35;  t.fb.sealFrame();  t.sendFrame();
    t.expectStatusSel = 3;
    t.checkLoaded(3, "statusSel 3");

    return t.finish("PASS: ProgramLoader testbench");
}
