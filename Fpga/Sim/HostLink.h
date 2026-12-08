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
//   sendSlot(slot, name)       send frames[slot], then check the FPGA acknowledges it with status 0
//   expectAck(status, name)    check the next acknowledgement
//   nextWord()                 take the next RX word (a data frame is split into its words)
// Frames of engine 1 have 10h added to their type (91, 92); the two engines share the queues here.
//   uartErrCount               framing errors counted so far (both directions)
//   raw                        every byte the FPGA sent, in order
//   markConsumed(), strayBytes()  everything received up to now is taken / bytes that came after that
//   checkLinkQuiet()           at the end of a test: nothing stray or unread came back and no framing errors
// UART_BIT_NS and CLK_27MHZ_HALF_NS are the link's bit time and the half period of the board's clock.
// A testbench that overrides settle() calls HostLinkBench::settle() in it.
#pragma once

#include <cstdint>
#include <cstdio>
#include <deque>
#include <string>
#include <vector>

#include "ClockBench.h"
#include "UartModel.h"

constexpr double UART_BIT_NS       = 8680.5556;     // 115200 baud
constexpr double CLK_27MHZ_HALF_NS = 18.5185;       // the board's 27 MHz clock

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

    // take the next complete frame from the FPGA (blocks, with a timeout)
    void getFrame() {
        waitBytes(4);
        if (raw.size() < rp + 4) {
            this->errors++;
            std::puts("FAIL: no frame from the FPGA");
            gaveUp = true;
        } else if ((raw[rp + 2] & ~0x10) == 0x81) {            // acknowledgement (91 from engine 1): status in the first payload byte
            waitBytes(6);
            ackQ.push_back(raw[rp + 4] & 7);
            rp += 6;
        } else {                                                // RX data: n little-endian words
            size_t n = raw[rp + 3];
            waitBytes(5 + 4 * n);
            for (size_t k = 0; k < n && rp + 7 + 4 * k < raw.size(); k++) {
                wordQ.push_back(static_cast<uint32_t>(raw[rp + 4 + 4 * k]) | static_cast<uint32_t>(raw[rp + 5 + 4 * k]) << 8 |
                                static_cast<uint32_t>(raw[rp + 6 + 4 * k]) << 16 | static_cast<uint32_t>(raw[rp + 7 + 4 * k]) << 24);
            }
            rp += 5 + 4 * n;
        }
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

    // send a frame and wait for its acknowledgement (stop-and-wait)
    void sendSlot(size_t slot, const std::string &name) {
        for (uint8_t b : frames[slot]) sendUartByte(b);
        expectAck(0, name);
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
    uartmodel::UartMonitor monitor;
    size_t                rp            = 0;
    size_t                consumedBytes = 0;
    std::deque<uint32_t>  ackQ;
    std::deque<uint32_t>  wordQ;
};
