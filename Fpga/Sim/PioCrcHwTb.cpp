// The CRC unit and the XOR instruction through PioLoadCore at real timing (27 MHz clock, 115200 baud): the run that `Tools/CrcHwCheck.py run` does on the board, replayed in
// simulation. The script comes from `CrcHwCheck.py script` (Build/Frames/CrcHw_manifest.txt, the load and data frames it names, and CrcHw_exp.txt): for each of six scenarios (CRC-16/USB,
// CRC-32, CRC-16/XMODEM with an MSB-first shift, CRC-5/USB over bytes, an odd parity bit, XOR) a load frame for CrcOffload.pio or XorProbe.pio, then one data frame per message (the
// bytes of the message, one to a TX word); every message is answered with the CRC value and the status `CRC good` (the XOR probe with the XOR). Every word the engine returns
// must be the one the Python reference model (Tools/PioCrcModel.py) predicted, which PioCrcModelTest.py checks against zlib, binascii and the USB CRC functions.
//
// The bus is the one of PioUsbDut with nothing on it: only the UART link and the engine matter here.
//
// C++ testbench for Verilator (top level PioUsbDut).
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "HostLink.h"
#include "VPioUsbDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 20000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;

class Bench : public HostLinkBench<VPioUsbDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) {
        dut.rstN  = 0;
        dut.devOe = 0;
        dut.devDp = 0;
        dut.devDm = 0;
    }
};

struct Entry {
    char        kind;      // 'L' a load frame, 'D' a data frame
    std::string path;
    int         rxWords;   // the words the engine answers a data frame with
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    std::vector<Entry> entries;
    if (std::ifstream manifest("Build/Frames/CrcHw_manifest.txt"); manifest) {
        std::string line;
        while (std::getline(manifest, line)) {
            std::istringstream in(line);
            Entry e{};
            if (in >> e.kind >> e.path) {
                if (e.kind == 'D') in >> e.rxWords;
                entries.push_back(e);
            }
        }
    }
    std::vector<uint32_t> expected;
    if (std::FILE *f = std::fopen("Build/Frames/CrcHw_exp.txt", "r")) {
        unsigned w;
        while (std::fscanf(f, "%x", &w) == 1) expected.push_back(w);
        std::fclose(f);
    }
    for (size_t i = 0; i < entries.size(); i++) t.readFrameFile(i, entries[i].path);
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    t.check("script read", entries.size() > 200 && expected.size() > 400, 1);

    size_t ei = 0;
    int wrong = 0, loads = 0, messages = 0;
    for (size_t i = 0; i < entries.size(); i++) {
        t.sendSlot(i, entries[i].kind == 'L' ? "load" : "message");
        if (entries[i].kind == 'L') {
            loads++;
            continue;
        }
        messages++;
        for (int w = 0; w < entries[i].rxWords; w++) {
            uint32_t got  = t.nextWord();
            uint32_t want = ei < expected.size() ? expected[ei] : 0xFFFFFFFE;
            if (got != want) {
                if (wrong < 8) std::printf("  frame %zu (%s), word %d (expected index %zu): got %08x want %08x\n", i, entries[i].path.c_str(), w, ei, got, want);
                wrong++;
            }
            ei++;
        }
        if (t.gaveUp) break;
    }
    std::printf("  %d programs loaded, %d messages, %zu words compared\n", loads, messages, ei);
    t.check("every word was the model's", wrong, 0);
    t.check("all expected words compared", static_cast<int>(ei), static_cast<int>(expected.size()));
    t.clocks(2000);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioCrcHw testbench");
}
