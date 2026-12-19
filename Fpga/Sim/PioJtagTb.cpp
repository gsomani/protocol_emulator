// JTAG master through PioLoadCore at real timing (30 MHz core clock, the chip's baud) against a JtagTapModel, the device on
// TDO (pad 3). The script and its checks are those of JtagScript.h, shared with PioJtagTapPioTb.
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include "HostLink.h"
#include "JtagScript.h"
#include "JtagTapModel.h"
#include "VPioLoadCoreDut.h"

namespace {


class Bench : public LoadCoreBench<VPioLoadCoreDut> {
public:
    Bench(int argc, char **argv) : LoadCoreBench(argc, argv) {}

    jtagmodel::JtagTapModel tap;      // the device on the bus

protected:
    bool settle() override {
        LoadCoreBench::settle();
        tap.update(dut.busValue & 1, (dut.busValue >> 1) & 1, (dut.busValue >> 2) & 1);
        return drive(dut.devOe, tap.tdoEnable << 3) | drive(dut.devOut, tap.tdoValue << 3);       // TDO is pad 3
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);
    jtagscript::runJtagScript(t, FRAME_DIR "JtagLoad.hex", t.tap, [] {});
    return t.finish("PASS: PioJtag testbench");
}
