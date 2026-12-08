// The two ends of an 8N1 UART line for the C++ testbenches, timed in nanoseconds (not in clocks of the design):
//   UartMonitor  decodes a line: a falling edge after idle is a start bit, the bits are sampled in their middles;
//                a stop bit that is low is a framing error (reported with the byte, frameError set; the line must
//                go high again before the next start bit is looked for).
//   UartTxModel  drives a line: start bit, 8 data bits LSB first, stop bit, one byte after the other.
// Both are called from the testbench's settle() (ClockBench.h) with the time and the line.
#pragma once

#include <cstdint>
#include <deque>
#include <functional>

namespace uartmodel {

constexpr double EPS_NS = 0.001;      // times are whole picoseconds: a wake-up at a computed time may come a little early

class UartMonitor {
public:
    explicit UartMonitor(double bitNs) : bitNs(bitNs) {}

    // the line at time nowNs; true when a byte has just been completed (then data, or frameError, says what came)
    bool sample(double nowNs, bool line) {
        bool done = false;
        if (state == IDLE) {
            if (prevLine && !line) {
                state = RECEIVING;
                startNs = nowNs;
                bit = 0;
            }
        } else if (state == RECEIVING) {
            while (state == RECEIVING && nowNs + EPS_NS >= startNs + (bit + 0.5) * bitNs) {
                if (bit == 0) {
                    if (line) state = IDLE;                       // a glitch, not a start bit
                } else if (bit <= 8) {
                    shift = static_cast<uint8_t>(shift >> 1 | (line ? 0x80 : 0));
                } else {
                    done       = true;
                    frameError = !line;
                    data       = shift;
                    state      = line ? IDLE : BREAK;
                }
                bit++;
            }
        } else if (line) {                                        // BREAK: wait for the line to go high
            state = IDLE;
        }
        prevLine = line;
        return done;
    }

    uint8_t data       = 0;
    bool    frameError = false;

private:
    enum { IDLE, RECEIVING, BREAK };
    double  bitNs;
    int     state    = IDLE;
    bool    prevLine = true;
    double  startNs  = 0;
    int     bit      = 0;
    uint8_t shift    = 0;
};

class UartTxModel {
public:
    // wakeAt asks the testbench for a step at a time (ClockBench::waker())
    UartTxModel(double bitNs, std::function<void(double)> wakeAt) : bitNs(bitNs), wakeAt(std::move(wakeAt)) {}

    // queue a byte; it goes out after the bytes before it
    void send(uint8_t b) { queue.push_back(b); }

    // a byte on the line or waiting
    bool busy() const { return active || !queue.empty(); }

    // the level of the line at time nowNs
    bool line(double nowNs) {
        if (active && nowNs + EPS_NS >= startNs + 10 * bitNs) active = false;
        if (!active && !queue.empty()) {
            active  = true;
            startNs = nowNs;
            frame   = static_cast<uint16_t>(0x200 | queue.front() << 1);       // stop, data, start (LSB first)
            queue.pop_front();
            for (int k = 1; k <= 10; k++) wakeAt(startNs + k * bitNs);
        }
        if (!active) return true;
        int bit = static_cast<int>((nowNs + EPS_NS - startNs) / bitNs);
        return (frame >> (bit > 9 ? 9 : bit)) & 1;
    }

private:
    double                      bitNs;
    std::function<void(double)> wakeAt;
    std::deque<uint8_t>         queue;
    bool                        active  = false;
    double                      startNs = 0;
    uint16_t                    frame   = 0;
};

}  // namespace uartmodel
