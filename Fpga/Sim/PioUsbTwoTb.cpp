// UsbHostNrzi (engine 0, the transmitter: NRZI coding, bit stuffing and the EOP in the program) and UsbHostRx (engine 1, the receiver) on the two engines of
// PioLoadCore, at real timing (27 MHz clock, 115200 baud serial link, 1.5 Mbps bus). The two engines share the IRQ flags: the transmitter sets flag 0 when it has
// sent a packet that wants an answer and released the bus, and the receiver, waiting for it, listens and captures 8 words of raw symbols, with fixed settings (no
// command word, a fixed time-out). The programs and the frames come from Tools/PioLoad.py and Tools/PioUsbNrzi.py (Build/Frames/UsbHostRxLoad.hex and
// UsbHostNrziLoad.hex, the script UsbTwo_<n>.hex, UsbTwo_rx.txt, UsbTwo_exp.txt). D+ is pad 1 and D- pad 2, on a bus (PioUsbDut) with the host's pull-downs, the
// device's pull-up and a C++ device (UsbDeviceModel.h) that decodes the host's packets and answers them.
// The script is a whole enumeration (PioUsbNrzi.py TwoEngineUsbHost.enumerate, the host of PioUsb.py on this pair): GET_DESCRIPTOR for the first 8 bytes of the
// device descriptor at address 0, SET_ADDRESS 5, the device descriptor and the configuration descriptor at address 5, SET_CONFIGURATION 1 and three polls of the
// interrupt endpoint. There is no bus reset in the transmitter: the device starts in its reset state.
// The testbench checks:
//   * every RX word the receiver returns is the word the Python model predicted (UsbTwo_exp.txt): the device's answers, SYNC to EOP and the idle J behind
//     it, or the all-ones word of a time-out, so the packets the transmitter made (NRZI, stuffing, EOP) were understood by the C++ device, which checks SYNC, the bit
//     stuffing, the PID, CRC5 and CRC16, and the receiver woke up at the right moment every time;
//   * the device ended up as the script says: address 5, configuration 1, three reports acknowledged, no packet it could not decode, and the host and the device
//     never drove the bus at the same time;
//   * the bus is idle J before the load and after the last transaction, and nothing stray came back.
//
// C++ testbench for Verilator (top level PioUsbDut).
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "HostLink.h"
#include "UsbDeviceModel.h"
#include "VPioUsbDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 4000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;
constexpr int    MAX_FRAMES  = 200;

class Bench : public HostLinkBench<VPioUsbDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) {
        dut.rstN  = 0;
        dut.devOe = 0;
        dut.devDp = 0;
        dut.devDm = 0;
    }

    // bytes the FPGA sent that nobody took yet: everything counted now must be consumed already
    void markConsumed() { consumedBytes = bytesSeen; }
    uint32_t strayBytes() const { return bytesSeen - consumedBytes; }

    usbmodel::Wire wire;
    int            contentionClocks = 0;
    int            hostDriveClocks  = 0;

protected:
    void beforeRisingEdge() override {
        usbmodel::Wire::Out out = wire.step(dut.dpLine, dut.dmLine);      // the device sees the bus as it is now
        dut.devOe = out.oe;
        dut.devDp = out.dp;
        dut.devDm = out.dm;
        if (dut.contention) contentionClocks++;
        if (dut.hostDriving) hostDriveClocks++;
        if (dut.respValid) bytesSeen++;
        HostLinkBench::beforeRisingEdge();
    }

private:
    uint32_t bytesSeen     = 0;
    uint32_t consumedBytes = 0;
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    std::vector<int> rxWords;
    if (std::FILE *f = std::fopen("Build/Frames/UsbTwo_rx.txt", "r")) {
        int n;
        while (rxWords.size() < MAX_FRAMES && std::fscanf(f, "%d", &n) == 1) rxWords.push_back(n);
        std::fclose(f);
    }
    std::vector<uint32_t> expected;
    if (std::FILE *f = std::fopen("Build/Frames/UsbTwo_exp.txt", "r")) {
        unsigned w;
        while (std::fscanf(f, "%x", &w) == 1) expected.push_back(w);
        std::fclose(f);
    }
    const int frameCount = static_cast<int>(rxWords.size());
    t.readFrameFile(0, "Build/Frames/UsbHostRxLoad.hex");
    t.readFrameFile(1, "Build/Frames/UsbHostNrziLoad.hex");
    for (int i = 0; i < frameCount; i++) t.readFrameFile(i + 2, "Build/Frames/UsbTwo_" + std::to_string(i) + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    t.check("frames read", frameCount > 30, 1);
    t.check("receiver load frame", t.frames[0].size() > 40, 1);
    t.check("transmitter load frame", t.frames[1].size() > 40, 1);
    t.check("expected words read", expected.size() > 100, 1);
    t.check("bus idles as J before the load: D+ low", t.dut.dpLine, 0);
    t.check("bus idles as J before the load: D- high", t.dut.dmLine, 1);

    t.sendSlot(0, "load the receiver (engine 1)");
    t.sendSlot(1, "load the transmitter (engine 0)");
    t.check("run", t.dut.run, 1);
    t.clocks(50);
    t.check("host not driving after the load", t.dut.hostDriving, 0);
    t.check("J after the load: D+", t.dut.dpLine, 0);
    t.check("J after the load: D-", t.dut.dmLine, 1);

    size_t ei = 0;
    int wrong = 0;
    for (int i = 0; i < frameCount; i++) {
        t.sendSlot(i + 2, "frame");
        for (int w = 0; w < rxWords[i]; w++) {
            uint32_t got  = t.nextWord();
            uint32_t want = ei < expected.size() ? expected[ei] : 0xFFFFFFFE;
            if (got != want) {
                t.check("RX word", got, want);
                std::printf("  (frame %d, word %d, expected index %zu)\n", i, w, ei);
                wrong++;
            }
            ei++;
        }
    }
    t.check("every RX word was the predicted one", wrong, 0);
    t.check("all RX words checked", static_cast<int>(ei), static_cast<int>(expected.size()));
    t.markConsumed();

    t.clocks(3000);
    // what the device saw and did
    t.check("bus resets seen (the transmitter has none)", t.wire.device.resets, 0);
    t.check("device address", t.wire.device.address, 5);
    t.check("device configuration", t.wire.device.config, 1);
    t.check("reports acknowledged", static_cast<int>(t.wire.device.counter), 3);
    t.check("packets that could not be decoded", t.wire.bad, 0);
    t.check("packets seen", t.wire.packets > 40, 1);
    t.check("host and device never drove together", t.contentionClocks, 0);
    t.check("host drove the bus", t.hostDriveClocks > 10000, 1);
    t.check("bus idles as J at the end: D+", t.dut.dpLine, 0);
    t.check("bus idles as J at the end: D-", t.dut.dmLine, 1);
    t.check("host not driving at the end", t.dut.hostDriving, 0);

    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioUsbTwo testbench");
}
