// The host side of the UART link, for the C++ testbenches that talk to PioLoadCore or a board
// top level over the serial line (PioLoadTb, PioLoadTopTb, PioI2cTb, PioPs2Tb, PioSwdTb).
//
// The model (the `Dut` wrapper of the testbench) must have these ports:
//   uartRx                    input,  the line to the FPGA (idle high)
//   respValid, respData[7:0]  output, a byte the FPGA sent back, from a HostUartRxDut monitor on uartTx
//   respErr, uartFrameError   output, framing errors seen by that monitor / by the FPGA's own receiver
// What this gives a testbench:
//   sendUartByte(b)            8N1, least significant bit first, bitNs per bit
//   readFrameFile(slot, path)  fill frames[slot] from a file of hex bytes (Build/Frames/*.hex)
//   sendSlot(slot, name)       send frames[slot], then check the FPGA acknowledges it with status 0
//   expectAck(status, name)    check the next acknowledgement
//   nextWord()                 take the next RX word (a data frame is split into its words)
// Frames of engine 1 have 10h added to their type (91, 92); the two engines share the queues here.
//   uartErrCount               framing errors counted so far
#pragma once

#include <cstdint>
#include <cstdio>
#include <deque>
#include <string>
#include <vector>

#include "ClockBench.h"

template <class Model>
class HostLinkBench : public ClockBench<Model> {
public:
    using Base = ClockBench<Model>;

    // bitNs: UART bit time; waitClocks: how long to wait for one frame before giving up
    HostLinkBench(int argc, char **argv, double halfClkNs, double timeoutNs, double bitNs, int waitClocks)
        : Base(argc, argv, halfClkNs, timeoutNs), bitNs(bitNs), waitClocks(waitClocks) {
        this->dut.uartRx = 1;
    }

    // ------------------------------------------------------------ what the FPGA sends back
    // wait until n more bytes have arrived (or give up after waitClocks)
    void waitBytes(size_t n) {
        for (int t = 0; resp.size() < rp + n && t < waitClocks; t++) this->clocks(1);
    }

    // take the next complete frame from the FPGA (blocks, with a timeout)
    void getFrame() {
        waitBytes(4);
        if (resp.size() < rp + 4) {
            this->errors++;
            std::puts("FAIL: no frame from the FPGA");
            gaveUp = true;
        } else if ((resp[rp + 2] & ~0x10) == 0x81) {            // acknowledgement (91 from engine 1): status in the first payload byte
            waitBytes(6);
            ackQ.push_back(resp[rp + 4] & 7);
            rp += 6;
        } else {                                                // RX data: n little-endian words
            size_t n = resp[rp + 3];
            waitBytes(5 + 4 * n);
            for (size_t k = 0; k < n && rp + 7 + 4 * k < resp.size(); k++) {
                wordQ.push_back(static_cast<uint32_t>(resp[rp + 4 + 4 * k]) | static_cast<uint32_t>(resp[rp + 5 + 4 * k]) << 8 |
                                static_cast<uint32_t>(resp[rp + 6 + 4 * k]) << 16 | static_cast<uint32_t>(resp[rp + 7 + 4 * k]) << 24);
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

    std::vector<std::vector<uint8_t>> frames;
    int  uartErrCount = 0;
    bool gaveUp       = false;        // a frame never arrived: stop waiting for the rest

protected:
    void beforeRisingEdge() override {
        if (this->dut.respValid) resp.push_back(this->dut.respData);
        if (this->dut.respErr || this->dut.uartFrameError) uartErrCount++;
    }

    double bitNs;
    int    waitClocks;

private:
    std::vector<uint8_t>  resp;
    size_t                rp = 0;
    std::deque<uint32_t>  ackQ;
    std::deque<uint32_t>  wordQ;
};
