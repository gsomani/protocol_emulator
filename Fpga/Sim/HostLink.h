// The host side of the UART link, for the C++ testbenches that talk to PioLoadCore or a board
// top level over the serial line (PioLoadTb, PioLoadTopTb, PioAsicTb and the protocol testbenches).
//
// The model (the `Dut` wrapper of the testbench) must have these ports:
//   uartRx          input,  the line to the FPGA (idle high)
//   uartTx          output, the line from the FPGA, decoded here (a UartMonitor, UartModel.h)
//   uartFrameError  output, framing errors seen by the FPGA's own receiver
// What this gives a testbench:
//   sendUartByte(b)            8N1, least significant bit first, bitNs per bit
//   readFrameFile(slot, path)  fill frames[slot] from a file of hex bytes (Build/Frames/*.hex)
//   loadFrames(names, first)   frames[first + i] = Build/Frames/<names[i]>.hex
//   sendFrame(slot, bad, flip) send frames[slot]; the byte at index bad (when >= 0) is sent with the bits of flip inverted
//   sendSlot(slot, name)       send the frames of frames[slot] one at a time (a slot may hold several back to back), each
//                              when the one before is acknowledged; every acknowledgement must be status 0, and a frame
//                              refused because the TX FIFO is full (status 6) is sent again a little later
//   expectAck(status, name)    check the next acknowledgement
//   nextWord()                 take the next RX word (a data frame is split into its words)
// Every frame from the FPGA is checked on the way: magic, type, length of an acknowledgement and checksum.
// Frames of engine 1 have 10h added to their type (91, 92); the two engines share the queues here.
//   uartErrCount               framing errors counted so far (both directions)
//   raw                        every byte the FPGA sent, in order
//   markConsumed(), strayBytes()  everything received up to now is taken / bytes that came after that
//   checkLinkQuiet()           at the end of a test: nothing stray or unread came back and no framing errors
// UART_BIT_NS and CLK_27MHZ_HALF_NS (ClockBench.h) are the link's bit time and the half period of the board's clock.
// A testbench that overrides settle() calls HostLinkBench::settle() in it.
//
// LoadCoreBench is a HostLinkBench at those speeds for a design with an active-low reset rstN (PioLoadCoreDut and the
// wrappers around it): it starts in reset, and releaseReset() lets the design out.
#pragma once

#include <cstdint>
#include <cstdio>
#include <deque>
#include <string>
#include <vector>

#include "ClockBench.h"
#include "UartModel.h"

template <class Model>
class HostLinkBench : public ClockBench<Model> {
public:
    using Base = ClockBench<Model>;

    // bitNs: UART bit time; waitClocks: how long to wait for one frame before giving up
    HostLinkBench(int argc, char **argv, double halfClkNs, double timeoutNs, double bitNs, int waitClocks)
        : Base(argc, argv, halfClkNs, timeoutNs), bitNs(bitNs), waitClocks(waitClocks), monitor(bitNs) {
        this->dut.uartRx = 1;
    }

    // ------------------------------------------------------------ what the FPGA sends back
    // wait until n more bytes have arrived (or give up after waitClocks)
    void waitBytes(size_t n) {
        for (int t = 0; raw.size() < rp + n && t < waitClocks; t++) this->clocks(1);
    }

    // take the next complete frame from the FPGA (blocks, with a timeout) and check its magic, type and checksum
    void getFrame() {
        waitBytes(4);
        if (raw.size() < rp + 4) {
            giveUp("no frame from the FPGA");
            return;
        }
        const bool   ack = (raw[rp + 2] & ~0x10) == 0x81;      // acknowledgement (91 from engine 1): status in the only payload byte
        const size_t len = ack ? 6 : 5 + 4 * size_t{raw[rp + 3]};   // else RX data: n little-endian words
        waitBytes(len);
        if (raw.size() < rp + len) {
            giveUp("a frame from the FPGA was cut short");
            return;
        }
        this->check("frame magic", raw[rp] << 8 | raw[rp + 1], 0xA55A);
        this->check("frame type", raw[rp + 2] & ~0x10, ack ? 0x81 : 0x82);
        if (ack) this->check("acknowledgement length", raw[rp + 3], 1);
        uint32_t sum = 0;
        for (size_t i = 2; i < len; i++) sum += raw[rp + i];
        this->check("frame checksum", sum & 0xFF, 0);
        if (ack) {
            ackQ.push_back(raw[rp + 4] & 7);
        } else {
            for (size_t k = 0; k < raw[rp + 3]; k++) {
                const uint8_t *w = &raw[rp + 4 + 4 * k];
                wordQ.push_back(static_cast<uint32_t>(w[0]) | static_cast<uint32_t>(w[1]) << 8 |
                                static_cast<uint32_t>(w[2]) << 16 | static_cast<uint32_t>(w[3]) << 24);
            }
        }
        rp += len;
    }

    // the status of the next acknowledgement, left at the front of the queue (0xFFFFFFFF when none came)
    uint32_t nextAck() {
        while (ackQ.empty() && !gaveUp) getFrame();
        return ackQ.empty() ? 0xFFFFFFFF : ackQ.front();
    }

    // the acknowledgement nextAck() looked at must be 0, and is taken; a frame still refused after every retry fails too
    void checkLastAck(const std::string &name, int retries, int maxRetries) {
        if (retries > maxRetries) this->check((name + " TX FIFO still full after retries").c_str(), retries, 0);
        expectAck(0, name);
    }

    void expectAck(uint32_t status, const std::string &name) {
        while (ackQ.empty() && !gaveUp) getFrame();
        if (gaveUp && ackQ.empty()) return;
        this->check((name + " ack status").c_str(), ackQ.front(), status);
        ackQ.pop_front();
    }

    // the next RX word; when no frame arrives it fails once and returns 0xFFFFFFFF (gaveUp is then set)
    uint32_t nextWord() {
        while (wordQ.empty() && !gaveUp) getFrame();
        if (wordQ.empty()) return 0xFFFFFFFF;
        uint32_t w = wordQ.front();
        wordQ.pop_front();
        return w;
    }

    // frames and words received but not taken yet (a check that nothing unexpected arrived)
    size_t pendingAcks() const { return ackQ.size(); }
    size_t pendingWords() const { return wordQ.size(); }
    // the bytes of raw that were decoded into frames
    size_t decodedBytes() const { return rp; }

    // ------------------------------------------------------------ frames to the FPGA
    void sendUartByte(uint8_t b) {
        this->dut.uartRx = 0;
        this->delay(bitNs);
        for (int k = 0; k < 8; k++) {
            this->dut.uartRx = (b >> k) & 1;
            this->delay(bitNs);
        }
        this->dut.uartRx = 1;
        this->delay(bitNs);
    }

    // frames[slot] = the hex bytes of a file; an unreadable file leaves the slot empty
    void readFrameFile(size_t slot, const std::string &path) {
        if (frames.size() <= slot) frames.resize(slot + 1);
        frames[slot].clear();
        std::FILE *f = std::fopen(path.c_str(), "r");
        if (!f) return;
        unsigned v;
        while (std::fscanf(f, "%x", &v) == 1) frames[slot].push_back(static_cast<uint8_t>(v));
        std::fclose(f);
    }

    // frames[first + i] = Build/Frames/<names[i]>.hex
    void loadFrames(const std::vector<std::string> &names, size_t first = 0) {
        for (size_t i = 0; i < names.size(); i++) readFrameFile(first + i, FRAME_DIR + names[i] + ".hex");
    }

    // send frames[slot]; the byte at index bad (when >= 0) gets the bits of flip inverted (a corrupted frame)
    void sendBytes(size_t slot, size_t from, size_t count) {
        for (size_t i = from; i < from + count; i++) sendUartByte(frames[slot][i]);
    }

    void sendFrame(size_t slot, int bad = -1, uint8_t flip = 0x40) {
        for (size_t i = 0; i < frames[slot].size(); i++) {
            sendUartByte(static_cast<int>(i) == bad ? frames[slot][i] ^ flip : frames[slot][i]);
        }
    }

    // the lengths of the frames that frames[slot] holds back to back (a tool splits a message longer than a data frame of
    // its target into several: PioFrame.buildDataFrames); 0 for bytes that are not a whole frame
    std::vector<size_t> frameLengths(size_t slot) const {
        const std::vector<uint8_t> &f = frames[slot];
        std::vector<size_t> lengths;
        for (size_t at = 0; at + 4 <= f.size();) {
            const uint8_t type = f[at + 2] & ~0x10, len = f[at + 3];
            const size_t bytes = 4 + (type == 0x01 ? 43 + 2 * len : 4 * len) + 1;      // load frame or data/IRQ frame, + checksum
            if (f[at] != 0xA5 || f[at + 1] != 0x5A || at + bytes > f.size()) return {0};
            lengths.push_back(bytes);
            at += bytes;
        }
        return lengths;
    }

    // send the frames of a slot one at a time, each when the one before is acknowledged (stop-and-wait, as the host tools do),
    // and check every acknowledgement is status 0. A frame refused because the engine's TX FIFO cannot take it yet (status 6:
    // a small FIFO, the ASIC's) is sent again after FULL_RETRY_CLOCKS, up to FULL_RETRIES times, as PioLink.sendWithResend does.
    void sendSlot(size_t slot, const std::string &name) {
        constexpr int FULL_RETRIES = 50, FULL_RETRY_CLOCKS = 30000;
        const std::vector<size_t> lengths = frameLengths(slot);
        if (lengths.size() == 1) {      // one frame (or bytes that are not one): as it is, with its status checked
            sendFrame(slot);
            int retries = 0;
            while (nextAck() == 6 && retries++ < FULL_RETRIES) { this->clocks(FULL_RETRY_CLOCKS); sendFrame(slot); }
            checkLastAck(name, retries, FULL_RETRIES);
            return;
        }
        size_t at = 0;
        for (size_t k = 0; k < lengths.size(); k++) {
            const std::string part = name + " (frame " + std::to_string(k + 1) + " of " + std::to_string(lengths.size()) + ")";
            sendBytes(slot, at, lengths[k]);
            int retries = 0;
            while (nextAck() == 6 && retries++ < FULL_RETRIES) { this->clocks(FULL_RETRY_CLOCKS); sendBytes(slot, at, lengths[k]); }
            checkLastAck(part, retries, FULL_RETRIES);
            at += lengths[k];
        }
    }

    // bytes the FPGA sent that nobody took yet: everything received now must be consumed already
    void markConsumed() { consumedBytes = raw.size(); }
    size_t strayBytes() const { return raw.size() - consumedBytes; }

    // 2000 clocks more, then: no bytes after the last markConsumed(), no RX words or acknowledgements left, no UART errors
    void checkLinkQuiet() {
        this->clocks(2000);
        this->check("no stray words and frames", strayBytes(), 0);
        this->check("no unread RX words", pendingWords(), 0);
        this->check("no unread acknowledgements", pendingAcks(), 0);
        this->check("uart errors", uartErrCount, 0);
    }

    std::vector<std::vector<uint8_t>> frames;
    std::vector<uint8_t> raw;         // every byte the FPGA sent
    int  uartErrCount = 0;
    bool gaveUp       = false;        // a frame never arrived: stop waiting for the rest

protected:
    void beforeRisingEdge() override {
        if (this->dut.uartFrameError) uartErrCount++;
    }

    bool settle() override {
        if (monitor.sample(this->nowNs(), this->dut.uartTx)) {
            raw.push_back(monitor.data);
            if (monitor.frameError) uartErrCount++;
        }
        return false;
    }

    double bitNs;
    int    waitClocks;

private:
    void giveUp(const char *why) {
        this->errors++;
        std::printf("FAIL: %s\n", why);
        gaveUp = true;
    }

    uartmodel::UartMonitor monitor;
    size_t                rp            = 0;
    size_t                consumedBytes = 0;
    std::deque<uint32_t>  ackQ;
    std::deque<uint32_t>  wordQ;
};

template <class Model>
class LoadCoreBench : public HostLinkBench<Model> {
public:
    LoadCoreBench(int argc, char **argv, int waitClocks = 6000000, double timeoutNs = 2e9)
        : HostLinkBench<Model>(argc, argv, LOAD_CORE_HALF_NS, timeoutNs, UART_BIT_NS, waitClocks) {
        this->dut.rstN = 0;
    }

    // 5 clocks in reset, release it just after an edge, then 10 clocks for the design to come up
    void releaseReset() {
        this->clocks(5);
        this->delay(1);
        this->dut.rstN = 1;
        this->clocks(10);
    }
};
