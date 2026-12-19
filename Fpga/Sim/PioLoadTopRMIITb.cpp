// The board top level with the Dock's RTL8201F, PioLoadTopRMII, against a model of that PHY's MDIO and RMII sides.
//
// MDIO: the model answers at PHY address 1 (not to the first frame: the PHY is still waking up, so MDIOSetup has to
// read the identifier again), drives the read data 250 ns after each rise of MDC (the datasheet allows 300) and keeps
// the registers MDIOSetup changes. The bench checks the reset (long enough, no MDIO frame during it), that the FPGA and
// the model never drive MDIO together, the values written (10BASE-T only advertised, link-down power saving off with
// the other bits of register 24 kept, autonegotiation restarted once), and that led4 blinks without a link and is on
// with one.
//
// RMII: the model takes TXD and TX_EN on every REF_CLK rise, checks they change only every 10 cycles from the start of
// TX_EN, and makes nibbles of the dibits. It sends each frame back on RXD and CRS_DV as the PHY would: CRS_DV first
// with RXD = 00 for a while off the grid, then the dibits, 10 cycles each. The first frame ends with CRS_DV going low
// with the data; the second starts with a shorter, odd preamble and ends with CRS_DV toggling for its last 3 nibbles
// (low in the first dibit of a nibble, high in the second), then one dibit of junk before CRS_DV stays low.
// The rest is PioLoadTopEthernetTb: load EthMacTX and EthMacRX over the serial line, the frames of
// Tools/PioEthernet.py script, nothing before the go, the frame on the line nibble for nibble, and the RX words with the
// frame after the SFD (written to Build/EthernetRMIIRxWords.txt for Tools/PioEthernet.py decode). And the MII timing:
// how many REF_CLK cycles after a rise of TX_CLK the top level's TXD and TX_EN change; RMIITX takes them 19 cycles
// after, through two flops, so at most MAX_MII_DELAY.
//
// The recorder (EthRecorder): the model also puts the frames on the four wires under J9 as a line would carry them
// (Manchester, 100 ns a bit, plus = the level and minus its complement, both high while idle): each TX dibit
// LINE_DELAY_NS after it went out on TXD, each frame it sends back from 500 ns after it starts (CRS_DV 3.2 us later).
// The bench loads EthRecRead on engine 1, arms with a TX_EN trigger, sends the short frame and reads the recording back
// over the serial line into Build/RecordingTX.txt; then the same with a CRS_DV trigger (the frame sent back) into
// Build/RecordingRX.txt. Tools/EthRecorder.py decode --check (make sim) finds the frame on the line and on the RMII.
//
// C++ testbench for Verilator (top level PioLoadTopRMIIDut).
#include <cstdint>
#include <cstdio>
#include <deque>
#include <string>
#include <vector>

#include "EthMacWords.h"
#include "HostLink.h"
#include "VPioLoadTopRMIIDut.h"

namespace {

constexpr int      MAX_MII_DELAY    = 15;      // REF_CLK cycles from a TX_CLK rise to a change of TXD or TX_EN
constexpr double   CLK_27MHZ_HALF_NS = 18.5185;   // this bench is not converted to the chip's clocks yet (not built): the 27 MHz board clock
constexpr int64_t  FRAME_WAIT       = 400000;  // 27 MHz clocks to wait for a frame on the line after the go (15 ms)
constexpr int      DIBIT_CYCLES     = 10;      // REF_CLK cycles of a dibit at 10 Mb/s
constexpr double   MDIO_DELAY_NS    = 250;     // the model's read data after a rise of MDC
constexpr int      RESET_CLOCKS     = 2000;    // PHY_RESET_CLOCKS of the Dut
constexpr uint16_t PSMR_OTHER_BITS  = 0x0123;  // the model's bits of register 24 besides bit 15, which must stay
constexpr double   LINE_DELAY_NS    = 600;     // TXD to the line
constexpr double   BIT_NS           = 100;     // a bit on the line
constexpr double   IDLE_AFTER_NS    = 250;     // the start of idle: high this long after the last bit
constexpr uint8_t  WIRES_IDLE       = 3;       // both wires high

// a change of a pair's wires ({plus, minus}) at a time
struct WireChange {
    double  ns;
    uint8_t wires;
};

uint8_t wiresOf(int level) { return static_cast<uint8_t>(level ? 2 : 1); }

// Manchester for one bit from `ns` (the first half the complement), appended to a pair's changes
void lineBit(std::deque<WireChange> &q, double ns, int bit) {
    q.push_back({ns, wiresOf(!bit)});
    q.push_back({ns + BIT_NS / 2, wiresOf(bit)});
}

// the start of idle after a frame's last bit, which ended at `ns`
void lineEnd(std::deque<WireChange> &q, double ns) {
    q.push_back({ns, wiresOf(1)});
    q.push_back({ns + IDLE_AFTER_NS, WIRES_IDLE});
}

// what the PHY sends on RXD and CRS_DV, one entry per REF_CLK cycle
struct RxCycle {
    uint8_t rxd;
    uint8_t crs;
};

class Bench : public HostLinkBench<VPioLoadTopRMIIDut> {
public:
    Bench(int argc, char **argv) : HostLinkBench(argc, argv, CLK_27MHZ_HALF_NS, 1e9, UART_BIT_NS, 3000000) {
        dut.keyRstN = 0;
        dut.dataRXRMII = 0;
        dut.validRXRMII = 0;
        dut.phyDriveMDIO = 0;
        dut.phyOutMDIO = 1;
        dut.tapTX = WIRES_IDLE;
        dut.tapRX = WIRES_IDLE;
        regs[0] = 0x3100;                      // 100 Mb/s, autonegotiation on, full duplex
        regs[1] = 0x7849;
        regs[2] = 0x001C;
        regs[3] = 0xC816;
        regs[4] = 0x01E1;                      // 10 and 100, half and full
        regs[24] = 0x8000 | PSMR_OTHER_BITS;   // link-down power saving on
    }

    // MDIO
    uint16_t regs[32] = {};
    bool     link = false;
    int      mdioFrames = 0, framesInReset = 0, framesWrongAddress = 0, writes = 0, restarts = 0, conflicts = 0;
    int      badTurnaround = 0;
    int64_t  resetLowClocks = 0;

    // RMII
    std::vector<std::vector<uint8_t>> txFrames;    // nibbles, as the model took them
    int64_t refClocks = 0;
    int     gridErrors = 0, oddDibits = 0;
    int     maxDelay = 0, lateChanges = 0, miiChanges = 0;

protected:
    void afterRisingEdge() override {
        if (!dut.rstPHYN) resetLowClocks++;
    }

    bool settle() override {
        HostLinkBench::settle();
        bool changed = false;
        if (dut.driveMDIO && dut.phyDriveMDIO) conflicts++;
        if (dut.clockMDIO && !lastMDC) mdioRise();
        lastMDC = dut.clockMDIO;
        if (pendingMDIO && nowNs() >= pendingAtNs) {
            pendingMDIO = false;
            changed |= drive(dut.phyDriveMDIO, pendingDrive);
            changed |= drive(dut.phyOutMDIO, pendingValue);
        }
        if (dut.clockREF && !lastREF) changed |= refRise();
        lastREF = dut.clockREF;
        changed |= applyLine(lineTX, dut.tapTX) | applyLine(lineRX, dut.tapRX);
        return changed;
    }

private:
    uint8_t lastMDC = 0, lastREF = 0;
    std::deque<WireChange> lineTX, lineRX;     // the changes still to come on each pair, in time order
    double  lastDibitLineNs = 0;               // the line time of the TX dibit taken last

    template <class Port>
    bool applyLine(std::deque<WireChange> &q, Port &port) {
        bool changed = false;
        while (!q.empty() && q.front().ns <= nowNs()) {
            changed |= drive(port, q.front().wires);
            q.pop_front();
        }
        if (!q.empty()) wakeAtNs(q.front().ns);
        return changed;
    }

    // ------------------------------------------------------------ MDIO (clause 22)
    int      ones = 0;                         // ones in a row while idle
    int      bitCount = -1;                    // bits of the frame after the preamble, -1 while idle
    uint32_t header = 0;                       // start, opcode, PHY address, register
    uint32_t data = 0;
    bool     reading = false, answering = false;
    uint16_t readValue = 0;
    bool     pendingMDIO = false;
    uint8_t  pendingDrive = 0, pendingValue = 1;
    double   pendingAtNs = 0;

    void driveLater(bool on, bool value) {
        pendingMDIO = true;
        pendingDrive = on;
        pendingValue = value;
        pendingAtNs = nowNs() + MDIO_DELAY_NS;
        wakeAtNs(pendingAtNs);
    }

    // a rise of MDC: the model reads MDIO, and for a read sets up the next bit
    void mdioRise() {
        const bool bit = dut.lineMDIO;
        if (bitCount < 0) {
            if (bit) {
                ones++;
            } else if (ones >= 32) {
                bitCount = 1;                  // the start's 0
                header = 0;
                data = 0;
            } else {
                ones = 0;
            }
            return;
        }
        bitCount++;
        if (bitCount <= 14) {
            header = header << 1 | bit;
            if (bitCount < 14) return;
            // the header is in: 01, opcode, address, register (bitCount 14 = the last register bit)
            const uint32_t op = header >> 10 & 3, address = header >> 5 & 0x1F;
            if ((header >> 12) != 1 || (op != 1 && op != 2)) {
                std::printf("FAIL MDIO: bad start or opcode %04x\n", header);
                errors++;
            }
            mdioFrames++;
            if (!dut.rstPHYN) framesInReset++;
            if (address != 1) framesWrongAddress++;
            reading = op == 2;
            answering = mdioFrames > 1 && address == 1;      // the first frame gets no answer
            readValue = regs[header & 0x1F];
            return;
        }
        if (reading) {
            // bitCount 15 = the first turnaround bit (nobody drives); the PHY then drives 0 and the 16 data bits
            if (bitCount == 15 && answering) driveLater(true, false);
            else if (bitCount >= 16 && bitCount < 32 && answering) driveLater(true, readValue >> (31 - bitCount) & 1);
            else if (bitCount == 32) {
                if (answering) driveLater(false, true);
                bitCount = -1;
                ones = 0;
            }
            return;
        }
        if (bitCount <= 16) {
            data = data << 1 | bit;
            if (bitCount == 16 && data != 2) badTurnaround++;
            if (bitCount == 16) data = 0;
            return;
        }
        data = data << 1 | bit;
        if (bitCount == 32) {
            const uint32_t reg = header & 0x1F;
            writes++;
            if (reg == 0 && (data & 0x0200)) restarts++;
            regs[reg] = static_cast<uint16_t>(reg == 0 ? data & ~0x0200u : data);   // restart clears itself
            bitCount = -1;
            ones = 0;
        }
    }

    // ------------------------------------------------------------ RMII
    bool                 inTX = false;
    int64_t              txStart = 0;
    uint8_t              lastTX = 0;
    std::vector<uint8_t> dibits;
    std::vector<RxCycle> rxQueue;              // what the PHY sends next, a cycle each
    size_t               rxNext = 0;
    uint8_t              lastClockTX = 1, lastMII = 0;
    int64_t              lastRiseTX = -1;

    // the frame sent back: some cycles of nothing, CRS_DV with RXD = 00, the preamble less `shortPreamble` dibits,
    // the rest, and CRS_DV toggling for the last `toggleNibbles` nibbles
    void queueFrame(const std::vector<uint8_t> &nibbles, int shortPreamble, int toggleNibbles) {
        std::vector<uint8_t> d;
        for (uint8_t n : nibbles) {
            d.push_back(n & 3);
            d.push_back(n >> 2 & 3);
        }
        d.erase(d.begin(), d.begin() + shortPreamble);
        const size_t toggleFrom = d.size() - 2 * static_cast<size_t>(toggleNibbles);
        rxQueue.assign(150, {0, 0});
        for (int k = 0; k < 37; k++) rxQueue.push_back({0, 1});
        for (size_t i = 0; i < d.size(); i++) {
            const uint8_t crs = i < toggleFrom ? 1 : (i - toggleFrom) % 2;
            for (int k = 0; k < DIBIT_CYCLES; k++) rxQueue.push_back({d[i], crs});
        }
        if (toggleNibbles > 0)
            for (int k = 0; k < DIBIT_CYCLES; k++) rxQueue.push_back({2, 0});     // a junk dibit after the data
        rxQueue.push_back({0, 0});
        rxNext = 0;
        // the same frame on the receive pair, whole (the PHY passes on less of the preamble), from 500 ns on
        double ns = nowNs() + 500;
        for (uint8_t n : nibbles)
            for (int b = 0; b < 4; b++, ns += BIT_NS) lineBit(lineRX, ns, n >> b & 1);
        lineEnd(lineRX, ns);
        wakeAtNs(lineRX.front().ns);
    }

    // just after every rise of REF_CLK: take TXD and TX_EN, drive RXD and CRS_DV, measure the MII timing
    bool refRise() {
        refClocks++;
        const uint8_t tx = static_cast<uint8_t>(dut.enableTXRMII << 2 | dut.dataTXRMII);
        if (!inTX && dut.enableTXRMII) {
            inTX = true;
            txStart = refClocks;
            dibits.clear();
        }
        if (inTX) {
            const int64_t phase = (refClocks - txStart) % DIBIT_CYCLES;
            if (tx != lastTX && phase != 0) gridErrors++;
            if (phase == DIBIT_CYCLES / 2) {
                if (dut.enableTXRMII) {
                    dibits.push_back(dut.dataTXRMII);
                    // the dibit started DIBIT_CYCLES / 2 cycles (of 20 ns) ago: its two bits on the line
                    lastDibitLineNs = nowNs() - 20.0 * (DIBIT_CYCLES / 2) + LINE_DELAY_NS;
                    lineBit(lineTX, lastDibitLineNs, dut.dataTXRMII & 1);
                    lineBit(lineTX, lastDibitLineNs + BIT_NS, dut.dataTXRMII >> 1 & 1);
                    wakeAtNs(lineTX.front().ns);
                } else {
                    lineEnd(lineTX, lastDibitLineNs + 2 * BIT_NS);
                    inTX = false;
                    if (dibits.size() % 2) oddDibits++;
                    std::vector<uint8_t> nibbles;
                    for (size_t i = 0; i + 1 < dibits.size(); i += 2)
                        nibbles.push_back(static_cast<uint8_t>(dibits[i] | dibits[i + 1] << 2));
                    txFrames.push_back(nibbles);
                    const bool second = txFrames.size() % 2 == 0;
                    queueFrame(nibbles, second ? 3 : 0, second ? 3 : 0);
                }
            }
        } else if (tx != lastTX) {
            gridErrors++;                      // TXD changed with TX_EN low
        }
        lastTX = tx;

        if (dut.clockTX && !lastClockTX) lastRiseTX = refClocks;
        lastClockTX = dut.clockTX;
        const uint8_t mii = static_cast<uint8_t>(dut.enableTX << 4 | dut.dataTX);
        if (mii != lastMII && lastRiseTX >= 0) {
            const int delay = static_cast<int>(refClocks - lastRiseTX);
            miiChanges++;
            if (delay > maxDelay) maxDelay = delay;
            if (delay > MAX_MII_DELAY) lateChanges++;
        }
        lastMII = mii;

        if (rxNext < rxQueue.size()) {
            const RxCycle c = rxQueue[rxNext++];
            return drive(dut.dataRXRMII, c.rxd) | drive(dut.validRXRMII, c.crs);
        }
        return false;
    }
};

}  // namespace

int main(int argc, char **argv) {
    Bench t(argc, argv);

    const std::vector<LineFrame> expected = readExpected(FRAME_DIR "Eth_frames.txt");
    t.check("frames in Eth_frames.txt", expected.size(), 2);
    t.loadFrames({"EthMacTXLoad", "EthMacRXLoad", "Eth_go", "Eth_go1", "EthRecReadLoad", "Rec_tx", "Rec_rx"});
    enum { LOAD_MAC, LOAD_RX, GO, GO_ENGINE1, REC_LOAD, REC_TX, REC_RX, FIRST_DATA };
    int dataFrames = 0;
    for (const LineFrame &f : expected) dataFrames += f.dataFrames;
    for (int k = 0; k < dataFrames; k++) t.readFrameFile(FIRST_DATA + k, FRAME_DIR "Eth_" + std::to_string(k) + ".hex");

    t.clocks(5);
    t.dut.keyRstN = 1;

    // the PHY's setup over MDIO
    for (int c = 0; c < 200000 && !t.dut.setupDone; c++) t.clocks(1);
    t.check("setup done", t.dut.setupDone, 1);
    t.check("PHY found", t.dut.foundPHY, 1);
    t.check("reset long enough", t.resetLowClocks >= RESET_CLOCKS, 1);
    t.check("MDIO frames during the reset", t.framesInReset, 0);
    t.check("MDIO frames to another address", t.framesWrongAddress, 0);
    t.check("MDIO frames: 2 identifier reads, 3 read-modify-writes", t.mdioFrames, 8);
    t.check("MDIO writes", t.writes, 3);
    t.check("write turnaround 10", t.badTurnaround, 0);
    t.check("register 4: 10BASE-T only", t.regs[4], 0x0061);
    t.check("register 24: power saving off, the rest kept", t.regs[24], PSMR_OTHER_BITS);
    t.check("register 0: autonegotiation on", t.regs[0], 0x3100);
    t.check("autonegotiation restarts", t.restarts, 1);
    std::printf("PHY set up over MDIO: %d frames, %d writes, reset low for %lld clocks\n", t.mdioFrames, t.writes,
                static_cast<long long>(t.resetLowClocks));

    // no link: led4 blinks; then the link comes up and it stays on
    int ledOn = 0, ledOff = 0;
    for (int c = 0; c < 45000; c++) {
        t.clocks(1);
        (t.dut.ledN >> 2 & 1) ? ledOff++ : ledOn++;
    }
    t.check("link down", t.dut.linkUp, 0);
    t.check("led4 blinks without a link", ledOn > 0 && ledOff > 0, 1);
    t.link = true;
    t.regs[1] |= 4;
    for (int c = 0; c < 45000 && !t.dut.linkUp; c++) t.clocks(1);
    t.check("link up", t.dut.linkUp, 1);
    ledOff = 0;
    for (int c = 0; c < 5000; c++) {
        t.clocks(1);
        if (t.dut.ledN >> 2 & 1) ledOff++;
    }
    t.check("led4 on with the link", ledOff, 0);

    t.sendSlot(LOAD_MAC, "load EthMacTX");
    t.sendSlot(LOAD_RX, "load EthMacRX");
    t.sendSlot(GO, "stray go");

    std::FILE *rxFile = std::fopen("Build/EthernetRMIIRxWords.txt", "w");
    if (!rxFile) {
        std::puts("FAIL: cannot write Build/EthernetRMIIRxWords.txt");
        return 1;
    }
    int slot = FIRST_DATA;
    for (size_t n = 0; n < expected.size(); n++) {
        const LineFrame &f = expected[n];
        const size_t before = t.txFrames.size();
        for (int k = 0; k < f.dataFrames; k++) t.sendSlot(slot++, "frame words");
        t.clocks(20000);
        t.check("no frame before the go", t.txFrames.size(), before);
        t.check("TX_EN low before the go", t.dut.enableTXRMII, 0);

        t.sendSlot(n == 0 ? GO : GO_ENGINE1, "go");
        for (int64_t c = 0; c < FRAME_WAIT && t.txFrames.size() == before; c++) t.clocks(1);
        t.check("one frame to the PHY", t.txFrames.size(), before + 1);
        if (t.txFrames.size() != before + 1) break;
        const std::vector<uint8_t> &got = t.txFrames.back();
        t.check("frame length in nibbles", got.size(), f.nibbles.size());
        size_t wrong = 0;
        for (size_t i = 0; i < got.size() && i < f.nibbles.size(); i++) {
            if (got[i] != f.nibbles[i] && wrong++ < 4) t.check(("nibble " + std::to_string(i)).c_str(), got[i], f.nibbles[i]);
        }
        t.check("wrong nibbles", wrong, 0);
        std::printf("frame %zu: %zu nibbles to the PHY as expected\n", n, got.size());

        std::vector<uint8_t> back;
        bool bad = false, ended = false;
        size_t words = 0;
        while (!ended && !t.gaveUp && words < 600) {
            const uint32_t word = t.nextWord();
            std::fprintf(rxFile, "%08x\n", word);
            words++;
            ended = wordNibbles(word, back, bad);
        }
        t.check("received frame ended", ended, 1);
        t.check("received words well formed", bad, 0);
        t.check("received nibbles", back.size(), f.nibbles.size() - ETH_START_NIBBLES);
        size_t wrongBack = 0;
        for (size_t i = 0; i < back.size() && i + ETH_START_NIBBLES < f.nibbles.size(); i++) {
            if (back[i] != f.nibbles[i + ETH_START_NIBBLES] && wrongBack++ < 4)
                t.check(("received nibble " + std::to_string(i)).c_str(), back[i], f.nibbles[i + ETH_START_NIBBLES]);
        }
        t.check("wrong received nibbles", wrongBack, 0);
        std::printf("frame %zu: %zu nibbles back from the PHY in %zu RX words\n", n, back.size(), words);
    }
    std::fclose(rxFile);

    // the recorder: EthRecRead on engine 1, then a recording triggered by TX_EN and one by CRS_DV, each of the short
    // frame (sent again, and sent back by the model)
    for (const char *name : {"TX", "RX"}) {
        const bool tx = name[0] == 'T';
        if (tx) t.sendSlot(REC_LOAD, "load EthRecRead");
        t.sendSlot(tx ? REC_TX : REC_RX, tx ? "arm (TX_EN)" : "arm (CRS_DV)");
        t.clocks(40000);                       // the RAM goes round on idle
        for (int k = 0; k < expected[0].dataFrames; k++) t.sendSlot(FIRST_DATA + k, "frame words");
        t.sendSlot(GO, "go");
        const std::string path = std::string("Build/Recording") + name + ".txt";
        std::FILE *recFile = std::fopen(path.c_str(), "w");
        if (!recFile) {
            std::printf("FAIL: cannot write %s\n", path.c_str());
            return 1;
        }
        const uint32_t first = t.nextWord(), second = t.nextWord();
        std::fprintf(recFile, "%08x\n%08x\n", first, second);
        t.check("recording magic", first & 0xFFFF, 0x5245);
        const uint32_t count = first >> 16, flags = second >> 24;
        t.check("recording: the RAM went round, the trigger", flags, tx ? 3u : 5u);
        const uint32_t streamWords = (8 + 2 * count + 3) / 4;
        for (uint32_t k = 2; k < streamWords && !t.gaveUp; k++) std::fprintf(recFile, "%08x\n", t.nextWord());
        std::fclose(recFile);
        std::printf("recording %s: %u words, trigger at word %u, read into %s\n", name, count, second & 0xFFFF,
                    path.c_str());
        t.clocks(20000);
    }

    t.clocks(20000);
    t.check("frames to the PHY", t.txFrames.size(), expected.size() + 2);
    t.check("TXD/TX_EN changes off the 10-cycle grid", t.gridErrors, 0);
    t.check("frames of an odd number of dibits", t.oddDibits, 0);
    t.check("MDIO driven by both ends", t.conflicts, 0);
    std::printf("MII: %d changes of TXD/TX_EN, the latest %d REF_CLK cycles after TX_CLK rose (at most %d)\n",
                t.miiChanges, t.maxDelay, MAX_MII_DELAY);
    t.check("MII changes too late after TX_CLK", t.lateChanges, 0);
    t.markConsumed();
    t.checkLinkQuiet();

    return t.finish("PASS: PioLoadTopRMII testbench");
}
