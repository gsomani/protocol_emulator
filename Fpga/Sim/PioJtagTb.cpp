// JTAG master through PioLoadCore at real timing (27 MHz clock, 115200 baud) against a JtagTapModel, the device on
// TDO (pad 3). The script and its checks are those of JtagScript.h, shared with PioJtagTapPioTb.
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include "HostLink.h"
#include "JtagScript.h"
#include "JtagTapModel.h"
#include "VPioLoadCoreDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;

class Bench : public HostLinkBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) { dut.rstN = 0; }

    jtagmodel::JtagTapModel tap;      // the device on the bus

protected:
    bool settle() override {
        HostLinkBench::settle();
        tap.update(dut.busValue & 1, (dut.busValue >> 1) & 1, (dut.busValue >> 2) & 1);
        return drive(dut.devOe, tap.tdoEnable << 3) | drive(dut.devOut, tap.tdoValue << 3);       // TDO is pad 3
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);
    jtagscript::runJtagScript(t, "Build/Frames/JtagLoad.hex", t.tap, [] {});
    return t.finish("PASS: PioJtag testbench");
}
