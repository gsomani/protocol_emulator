// The USB enumeration testbenches (PioUsbTb, PioUsbNrziRxTb, PioUsbTwoTb): a host program on the engines of
// PioLoadCore runs a whole enumeration (GET_DESCRIPTOR for the first 8 bytes of the device descriptor at address 0,
// SET_ADDRESS 5, the device and configuration descriptors at address 5, SET_CONFIGURATION 1 and three polls of the
// interrupt endpoint) against a C++ device (UsbDeviceModel.h) on the bus of UsbBench.h. The programs and the script
// come from Build/Frames/<script>_<n>.hex, <script>_rx.txt (the RX words of each frame) and <script>_exp.txt (every RX
// word, as the Python model predicts it).
//   UsbEnumerationBench  the bench: steps the device at every clock and counts the clocks the host drove the bus and
//                        those where both drove it
//   runEnumeration()     loads the programs, sends the script and checks:
//     * every RX word is the predicted one: the device's answers, SYNC to EOP and the idle J behind it;
//     * the device ended up as the script says: the bus resets, address 5, configuration 1, three reports
//       acknowledged, no packet it could not decode, and the host and the device never drove the bus together;
//     * the bus is idle J before the load and after the last transaction, and nothing stray came back.
#pragma once

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "UsbBench.h"
#include "UsbDeviceModel.h"

template <class Model>
class UsbEnumerationBench : public UsbBench<Model> {
public:
    static constexpr double TIMEOUT_NS  = 4000000000.0;
    static constexpr int    WAIT_CLOCKS = 6000000;

    UsbEnumerationBench(int argc, char **argv)
        : UsbBench<Model>(argc, argv, CLK_27MHZ_HALF_NS, TIMEOUT_NS, UART_BIT_NS, WAIT_CLOCKS) { this->dut.rstN = 0; }

    usbmodel::Wire wire;
    int            contentionClocks = 0;
    int            hostDriveClocks  = 0;

protected:
    void beforeRisingEdge() override {
        usbmodel::Wire::Out out = wire.step(this->dpLine(), this->dmLine());      // the device sees the bus as it is now
        this->deviceDrives(out.oe, out.dp, out.dm);
        if (this->contention()) contentionClocks++;
        if (this->hostDriving()) hostDriveClocks++;
        UsbBench<Model>::beforeRisingEdge();
    }
};

// a load frame of the host: Build/Frames/<file>.hex, and its name in the checks
struct UsbLoadFrame {
    std::string file;
    std::string name;
};

// script: the prefix of the script's files in Build/Frames; loads: sent in this order before the script;
// busResets: the resets the device must have seen
template <class Bench>
void runEnumeration(Bench &t, const std::string &script, const std::vector<UsbLoadFrame> &loads, int busResets) {
    constexpr size_t MAX_FRAMES = 200;
    const std::string frames = "Build/Frames/" + script;
    std::vector<int> rxWords;
    if (std::FILE *f = std::fopen((frames + "_rx.txt").c_str(), "r")) {
        int n;
        while (rxWords.size() < MAX_FRAMES && std::fscanf(f, "%d", &n) == 1) rxWords.push_back(n);
        std::fclose(f);
    }
    std::vector<uint32_t> expected;
    if (std::FILE *f = std::fopen((frames + "_exp.txt").c_str(), "r")) {
        unsigned w;
        while (std::fscanf(f, "%x", &w) == 1) expected.push_back(w);
        std::fclose(f);
    }
    const int    frameCount = static_cast<int>(rxWords.size());
    const size_t first      = loads.size();         // the slot of the script's first frame
    for (size_t i = 0; i < loads.size(); i++) t.readFrameFile(i, "Build/Frames/" + loads[i].file + ".hex");
    for (int i = 0; i < frameCount; i++) t.readFrameFile(first + i, frames + "_" + std::to_string(i) + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    t.check("frames read", frameCount > 30, 1);
    for (size_t i = 0; i < loads.size(); i++) t.check((loads[i].name + " frame").c_str(), t.frames[i].size() > 40, 1);
    t.check("expected words read", expected.size() > 100, 1);
    t.check("bus idles as J before the load: D+ low", t.dpLine(), 0);
    t.check("bus idles as J before the load: D- high", t.dmLine(), 1);

    for (size_t i = 0; i < loads.size(); i++) t.sendSlot(i, loads[i].name);
    t.check("run", t.dut.run, 1);
    t.clocks(50);
    t.check("host not driving after the load", t.hostDriving(), 0);
    t.check("J after the load: D+", t.dpLine(), 0);
    t.check("J after the load: D-", t.dmLine(), 1);

    size_t ei    = 0;
    int    wrong = 0;
    for (int i = 0; i < frameCount; i++) {
        t.sendSlot(first + i, "frame");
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
    t.check("bus resets seen", t.wire.device.resets, busResets);
    t.check("device address", t.wire.device.address, 5);
    t.check("device configuration", t.wire.device.config, 1);
    t.check("reports acknowledged", static_cast<int>(t.wire.device.counter), 3);
    t.check("packets that could not be decoded", t.wire.bad, 0);
    t.check("packets seen", t.wire.packets > 40, 1);
    t.check("host and device never drove together", t.contentionClocks, 0);
    t.check("host drove the bus", t.hostDriveClocks > 10000, 1);
    t.check("bus idles as J at the end: D+", t.dpLine(), 0);
    t.check("bus idles as J at the end: D-", t.dmLine(), 1);
    t.check("host not driving at the end", t.hostDriving(), 0);

    t.checkLinkQuiet();
}
