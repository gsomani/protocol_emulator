// A PS/2 keyboard for the testbench (the Pico's Ps2Device firmware does the same): open-drain CLK and DATA (the
// testbench resolves them as wire-AND with pull-ups; the model only pulls low, clkLow and dataLow), clock 12.5 kHz.
// It answers host commands the way a keyboard does, after a pause:
//   FF reset            -> FA AA
//   ED set LEDs         -> FA, then the next byte (the LED mask) -> FA
//   EE echo             -> EE
//   F2 identify         -> FA AB 83
//   F4 enable reporting -> FA, then the scan codes 1C F0 1C E0 75 E0 F0 75
//   a byte with bad parity -> FE (resend)
//   anything else       -> FA
// The host starts a send by holding CLK low for at least 100 us and then pulling DATA low and releasing CLK; the model
// clocks in 8 data bits, the parity bit and the stop bit, and acknowledges with DATA low and one more clock pulse.
// The model is a loop that waits between its steps (it looks at the bus every microsecond while idle); it is called
// from the testbench's settle() (ClockBench.h) with the time and the bus levels, and asks for a step when it waits.
#pragma once

#include <cstdint>
#include <functional>

namespace ps2model {

class Ps2DeviceModel {
public:
    // wakeAt asks the testbench for a step at a time (ClockBench::waker())
    explicit Ps2DeviceModel(std::function<void(double)> wakeAt, double halfNs = 40000.0, double replyNs = 1000000.0,
                            double gapNs = 300000.0)
        : wakeAt(std::move(wakeAt)), halfNs(halfNs), replyNs(replyNs), gapNs(gapNs) {}

    // runs the steps that are due; it stops after a step that changed what the model drives (the testbench then
    // evaluates the design and calls again at the same time, so the next step sees the bus with the new drive)
    void update(double nowNs, bool clk, bool data) {
        while (nowNs + EPS_NS >= resumeNs) {
            bool clkWas = clkLow, dataWas = dataLow;
            step(nowNs, clk, data);
            if (resumeNs > nowNs + EPS_NS) wakeAt(resumeNs);
            if (clkLow != clkWas || dataLow != dataWas) break;
        }
    }

    bool clkLow = false, dataLow = false;        // what the model drives

    // what the testbench checks
    int     rxCount = 0, parityErrCount = 0, sentCount = 0, inhibitCount = 0;
    uint8_t rxBytes[32] = {};
    double  minInhibitNs = 1.0e9;

private:
    static constexpr double EPS_NS = 0.001;      // times are whole picoseconds: a wake-up may come a little early

    enum { LOOP, INHIBIT_CHECK, INHIBIT_HOLD, SEND_WAIT, SEND, RECEIVE };

    void after(double nowNs, double ns) { resumeNs = nowNs + ns; }
    void push(uint8_t b) { queue[qTail++ % 32] = b; }

    void step(double now, bool clk, bool data) {
        switch (state) {
            case LOOP:
                if (!clk && !clkLow) {
                    // the host holds the clock low: a send request if DATA is then pulled low (checked again after a
                    // moment, as the SystemVerilog model did)
                    state = INHIBIT_CHECK;
                    after(now, 100);
                } else if (qHead != qTail) {
                    state = SEND_WAIT;
                    after(now, firstOfReply ? replyNs : gapNs);
                } else {
                    after(now, 1000);
                }
                break;
            case INHIBIT_CHECK:
                if (!clk && !clkLow) {
                    inhibitCount++;
                    t0    = now - 100;
                    state = INHIBIT_HOLD;
                } else {
                    state = LOOP;
                }
                after(now, 0);
                break;
            case INHIBIT_HOLD:
                if (!clk) {
                    after(now, 1000);
                } else {
                    if (now - t0 < minInhibitNs) minInhibitNs = now - t0;
                    state = data ? LOOP : RECEIVE;
                    bit   = 0;
                    phase = 0;
                    after(now, 0);
                }
                break;
            case SEND_WAIT:
                if (clk && data) {
                    firstOfReply = false;
                    uint8_t b    = queue[qHead % 32];
                    frame        = static_cast<uint16_t>(1 << 10 | !__builtin_parity(b) << 9 | b << 1);   // stop, odd parity, data, start
                    state        = SEND;
                    bit          = 0;
                    phase        = 0;
                } else {
                    state = LOOP;
                }
                after(now, 0);
                break;
            case SEND:                                   // one frame: start, 8 data bits LSB first, odd parity, stop
                switch (phase++) {
                    case 0: dataLow = !(frame >> bit & 1);  after(now, halfNs / 2.0); break;
                    case 1: clkLow = true;                  after(now, halfNs); break;
                    case 2: clkLow = false;                 after(now, halfNs / 2.0); break;
                    default:
                        phase = 0;
                        if (++bit == 11) {
                            dataLow = false;
                            sentCount++;
                            qHead++;
                            state = LOOP;
                        }
                        after(now, 0);
                }
                break;
            case RECEIVE:                                // a byte from the host: it has released CLK with DATA low
                switch (phase++) {
                    case 0: clkLow = true;  after(now, halfNs); break;
                    case 1:
                        if (bit < 8) hostByte = static_cast<uint8_t>((hostByte & ~(1 << bit)) | data << bit);   // sampled at the rising edge
                        else if (bit == 8) hostParity = data;
                        else hostStop = data;
                        clkLow = false;
                        after(now, halfNs);
                        break;
                    case 2:
                        if (++bit < 10) phase = 0;
                        else dataLow = true;             // acknowledge
                        after(now, phase == 0 ? 0 : 5000);
                        break;
                    case 3: clkLow = true;  after(now, halfNs); break;
                    default:
                        clkLow  = false;
                        dataLow = false;
                        rxBytes[rxCount++ % 32] = hostByte;
                        reply();
                        state = LOOP;
                        after(now, 0);
                }
                break;
        }
    }

    void reply() {
        firstOfReply = true;
        if (__builtin_parity(hostByte) == hostParity || !hostStop) {    // odd parity: ones in data + parity must be odd
            parityErrCount++;
            push(0xFE);
        } else if (ledNext) {
            ledNext = false;
            push(0xFA);
        } else {
            switch (hostByte) {
                case 0xFF: push(0xFA); push(0xAA); break;
                case 0xED: push(0xFA); ledNext = true; break;
                case 0xEE: push(0xEE); break;
                case 0xF2: push(0xFA); push(0xAB); push(0x83); break;
                case 0xF4:
                    for (uint8_t b : {0xFA, 0x1C, 0xF0, 0x1C, 0xE0, 0x75, 0xE0, 0xF0, 0x75}) push(b);
                    break;
                default: push(0xFA);
            }
        }
    }

    std::function<void(double)> wakeAt;
    double   halfNs, replyNs, gapNs;
    int      state    = LOOP;
    double   resumeNs = 0;           // the next step is due then
    int      bit = 0, phase = 0;
    uint16_t frame = 0;
    double   t0 = 0;
    uint8_t  hostByte = 0;
    bool     hostParity = false, hostStop = false;
    uint8_t  queue[32] = {};
    int      qHead = 0, qTail = 0;
    bool     ledNext = false;
    bool     firstOfReply = false;   // the next byte starts a reply (longer pause)
};

}  // namespace ps2model
