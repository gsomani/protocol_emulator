// A UART through PioLoadCore at real timing (27 MHz clock, 115200 baud on the serial link and on the UART under test): the
// receiver and the transmitter are loaded one after the other, as on the board (the engine has one state machine), with the
// frames of Tools/PioLoad.py and Tools/PioUart.py (Build/Frames/UartRxLoad.hex, UartTxLoad.hex, Uart_tx.hex). The settings are
// those of the board test: the state machine clocked at 27 MHz / 29.296875 (8 cycles per bit), the FPGA's RX on pad 0 and its
// TX on pad 1.
//   1. UartRx.pio loaded: a peer UART (PioUartDut) sends 12 bytes, among them 00, FF, 55 and AA, and every byte comes back to
//      the host as an RX word with the byte in bits 31:24, in order.
//   2. UartTx.pio loaded: the host sends 8 bytes in one data frame and an independent UART receiver on pad 1 decodes exactly
//      those bytes, in order, with no framing error; the pin idles high before, between and after.
//   3. Full duplex on the loader's two engines (they share the pads): the transmitter stays on engine 0, the receiver is loaded
//      on engine 1 (type 11 load frame); the host sends 8 bytes to engine 0 while the peer sends 12 bytes to the receiver:
//      all of them come out of the TX pin and back as RX words of engine 1 (type 92), none lost or mixed up.
//   4. The same with the roles swapped: the transmitter on engine 1 (type 12 data frames), the receiver on engine 0.
//
// C++ testbench for Verilator (top level PioUartDut).
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "HostLink.h"
#include "VPioUartDut.h"

namespace {

constexpr double BIT_NS      = 8680.5556;   // 115200 baud
constexpr double HALF_CLK_NS = 18.5185;     // 27 MHz clock
constexpr double TIMEOUT_NS  = 2000000000.0;
constexpr int    WAIT_CLOCKS = 6000000;

// the bytes the peer sends, and the bytes the host has the transmitter send (PioUart.py SIM_TX_BYTES)
const uint8_t PEER_BYTES[12] = {0x41, 0x55, 0x20, 0x7E, 0x41, 0x55, 0x21, 0x7D, 0x00, 0xFF, 0x55, 0xAA};
const uint8_t TX_BYTES[8]    = {0x41, 0x55, 0x20, 0x7E, 0x00, 0xFF, 0x55, 0xAA};

class Bench : public HostLinkBench<VPioUartDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, HALF_CLK_NS, TIMEOUT_NS, BIT_NS, WAIT_CLOCKS) {
        dut.rstN      = 0;
        dut.peerData  = 0;
        dut.peerValid = 0;
    }

    // hold valid until a clock edge at which ready was high (the byte is taken then)
    void peerSend(uint8_t b) {
        dut.peerData  = b;
        dut.peerValid = 1;
        do clocks(1); while (!readyAtEdge);
        dut.peerValid = 0;
    }

    // bytes the FPGA sent that nobody took yet: everything counted now must be consumed already
    void markConsumed() { consumedBytes = bytesSeen; }
    uint32_t strayBytes() const { return bytesSeen - consumedBytes; }

    std::vector<uint8_t> monitored;   // every byte decoded on the FPGA's TX pin
    int                  monErrors = 0;

protected:
    void beforeRisingEdge() override {
        readyAtEdge = dut.peerReady;
        if (dut.monValid) monitored.push_back(dut.monData);
        if (dut.monErr) monErrors++;
        if (dut.respValid) bytesSeen++;
        HostLinkBench::beforeRisingEdge();
    }

private:
    bool     readyAtEdge   = false;
    uint32_t bytesSeen     = 0;
    uint32_t consumedBytes = 0;
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    t.readFrameFile(0, "Build/Frames/UartRxLoad.hex");
    t.readFrameFile(1, "Build/Frames/UartTxLoad.hex");
    t.readFrameFile(2, "Build/Frames/Uart_tx.hex");
    t.readFrameFile(3, "Build/Frames/UartRxLoad1.hex");
    t.readFrameFile(4, "Build/Frames/UartTxLoad1.hex");
    t.readFrameFile(5, "Build/Frames/Uart_tx1.hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    t.check("load frames read", t.frames[0].size() > 40 && t.frames[1].size() > 40, 1);
    t.check("data frame read", t.frames[2].size() > 0, 1);
    t.check("idle: RX and TX pins high", t.dut.busValue, 3);

    // ---- half 1: the receiver
    t.sendSlot(0, "load receiver");
    t.check("run", t.dut.run, 1);
    t.clocks(20);
    t.check("RX pin idles high", t.dut.busValue & 1, 1);
    for (int k = 0; k < 12; k++) {
        t.peerSend(PEER_BYTES[k]);
        uint32_t word = t.nextWord();                           // one byte at a time: the host link is slower than the UART
        t.check("received byte", word >> 24, PEER_BYTES[k]);
        t.check("RX word has nothing in the low bits", word & 0x00FFFFFF, 0);
    }
    t.clocks(3000);
    t.check("no unread RX words", t.pendingWords(), 0);

    // ---- half 2: the transmitter
    t.sendSlot(1, "load transmitter");
    t.clocks(50);
    t.check("TX pin idles high after the load", (t.dut.busValue >> 1) & 1, 1);
    t.check("nothing sent yet", static_cast<int>(t.monitored.size()), 0);
    t.sendSlot(2, "send bytes");
    for (int wait = 0; wait < 400 && t.monitored.size() < 8; wait++) t.clocks(1000);
    t.clocks(3000);
    t.check("bytes sent", static_cast<int>(t.monitored.size()), 8);
    for (size_t k = 0; k < 8 && k < t.monitored.size(); k++) t.check("sent byte", t.monitored[k], TX_BYTES[k]);
    t.check("framing errors on the TX pin", t.monErrors, 0);
    t.check("TX pin idles high at the end", (t.dut.busValue >> 1) & 1, 1);

    // ---- full duplex: transmitter on engine 0 (still loaded), receiver on engine 1
    t.sendSlot(3, "load receiver on engine 1");
    t.clocks(50);
    size_t monBase = t.monitored.size();
    t.sendSlot(2, "send bytes on engine 0");                // the transmitter starts; the peer talks while it does
    for (int k = 0; k < 12; k++) {
        t.peerSend(PEER_BYTES[k]);
        uint32_t word = t.nextWord();
        t.check("duplex received byte", word >> 24, PEER_BYTES[k]);
    }
    for (int wait = 0; wait < 400 && t.monitored.size() < monBase + 8; wait++) t.clocks(1000);
    t.clocks(3000);
    t.check("duplex bytes sent", static_cast<int>(t.monitored.size() - monBase), 8);
    for (size_t k = 0; k < 8 && monBase + k < t.monitored.size(); k++) t.check("duplex sent byte", t.monitored[monBase + k], TX_BYTES[k]);
    t.check("duplex framing errors on the TX pin", t.monErrors, 0);

    // ---- the roles swapped: transmitter on engine 1, receiver on engine 0
    t.sendSlot(4, "load transmitter on engine 1");
    t.sendSlot(0, "load receiver on engine 0");
    t.clocks(50);
    monBase = t.monitored.size();
    t.sendSlot(5, "send bytes on engine 1");
    for (int k = 0; k < 12; k++) {
        t.peerSend(PEER_BYTES[k]);
        uint32_t word = t.nextWord();
        t.check("swapped received byte", word >> 24, PEER_BYTES[k]);
    }
    for (int wait = 0; wait < 400 && t.monitored.size() < monBase + 8; wait++) t.clocks(1000);
    t.clocks(3000);
    t.check("swapped bytes sent", static_cast<int>(t.monitored.size() - monBase), 8);
    for (size_t k = 0; k < 8 && monBase + k < t.monitored.size(); k++) t.check("swapped sent byte", t.monitored[monBase + k], TX_BYTES[k]);
    t.check("swapped framing errors on the TX pin", t.monErrors, 0);
    t.check("TX pin idles high at the very end", (t.dut.busValue >> 1) & 1, 1);

    t.markConsumed();                                       // everything the FPGA sent has been read; nothing more may come
    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);

    return t.finish("PASS: PioUart testbench");
}
