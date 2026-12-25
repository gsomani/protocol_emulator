// A multidrop SWD debug port for the testbench (SW-DP v2 behaviour, like the RP2040 and RP2350):
//  * it listens after a line reset (at least 50 clocks of SWDIO high, then a low idle clock) and ignores everything,
//    without driving SWDIO, until a TARGETSEL write names it (targetId);
//  * a request is 8 bits (start, APnDP, RnW, A2, A3, parity, stop, park); a bad one makes it deaf until the next line
//    reset (the 16-bit JTAG-to-SWD select sequence looks like one, so badRequestCount is 1 after a normal connect);
//  * a selected DP acknowledges OK (or WAIT for the first waitFirst requests), then reads return 32 data bits and a
//    parity bit, writes take 32 data bits and a parity bit;
//  * registers: DP 0 DPIDR (read) / ABORT (write), 4 CTRL/STAT (the power-up request bits are echoed as acknowledge
//    bits), 8 SELECT, C RDBUFF (read; a write there is TARGETSEL).
// Timing follows the protocol: the target samples SWDIO on rising SWCLK edges and drives its acknowledge and data just
// after a rising edge (driveEn, driveVal), so the host sees each bit before the next one.
// Edge numbers count rising edges from the request's start bit: 1-8 request, 9 turnaround, 10-12 acknowledge, then
// data (read: 12 to 44, parity after 44; write: 14 to 45, parity at 46).
// update() is called with the pins (from the testbench's settle(), ClockBench.h, or from a stand-in for a CPU that
// steps it); the model acts on the rising edges of SWCLK.
#pragma once

#include <cstdint>

namespace swdmodel {

class SwdTargetModel {
public:
    explicit SwdTargetModel(int waitFirst = 0, uint32_t targetId = 0x01002927, uint32_t dpidr = 0x0BC12477)
        : targetId(targetId), dpidr(dpidr), waitsLeft(waitFirst) {}

    void update(bool swclk, bool swdio) {
        if (first) prevClk = swclk;                  // the level the bus starts with is not an edge
        first = false;
        if (swclk && !prevClk) rise(swdio);
        prevClk = swclk;
    }

    bool driveEn = false, driveVal = true;           // what the model drives on SWDIO

    // what the testbench checks
    uint32_t requestCount = 0, okCount = 0, waitCount = 0, badRequestCount = 0, tselCount = 0;
    uint32_t resetCount = 0, dataParityErrors = 0;
    bool     selected = false;
    uint32_t select = 0, ctrlStat = 0, rdBuff = 0, lastWriteData = 0, lastWriteAddr = 0;
    bool     lastWriteAp = false;

private:
    enum { S_IDLE, S_REQ, S_XFER, S_ERR };

    static bool parity(uint32_t v) { return __builtin_parity(v); }

    uint32_t readValue(bool apSel, unsigned a) const {
        if (apSel) return 0;
        switch (a) {
            case 0:  return dpidr;
            case 1:  return ctrlStat | ((ctrlStat >> 28 & 1) ? 0x20000000u : 0)        // CDBGPWRUPREQ -> ACK
                                     | ((ctrlStat >> 30 & 1) ? 0x80000000u : 0);       // CSYSPWRUPREQ -> ACK
            case 2:  return select;
            default: return rdBuff;
        }
    }

    void rise(bool s) {
        switch (state) {
            // waiting for a request: ones are counted for the line reset, a 1 after a 0 starts a request
            case S_IDLE:
            case S_ERR:
                if (s) {
                    if (state == S_IDLE && ready && !prevBit) {
                        state = S_REQ;  n = 1;  req = 0x80;
                    } else {
                        ones++;
                    }
                } else {
                    if (ones >= 50) {
                        ready = true;  selected = false;  state = S_IDLE;  resetCount++;
                    }
                    ones = 0;
                }
                prevBit = s;
                break;
            case S_REQ:
                n++;
                req = static_cast<uint8_t>(s << 7 | req >> 1);             // bits arrive LSB first
                if (n == 8) {
                    ap = req >> 1 & 1;  rnw = req >> 2 & 1;  addr = req >> 3 & 3;
                    bool par = (req >> 5 & 1) != (ap ^ rnw ^ (req >> 3 & 1) ^ (req >> 4 & 1));
                    if (!(req & 1) || (req >> 6 & 1) || !(req >> 7 & 1) || par) {
                        badRequestCount++;  state = S_ERR;
                        // a line reset that began while idle was read as a request: its ones count towards the 50
                        for (ones = 0; ones < 8 && (req & (0x80 >> ones)); ones++) {}
                    } else {
                        isTsel = !ap && !rnw && addr == 3;
                        if (!isTsel && !selected) {                         // not addressed: stay silent
                            state = S_ERR;  ones = 0;
                        } else {
                            requestCount++;
                            if (!isTsel) {
                                if (waitsLeft > 0) { waitsLeft--;  ack = 2;  waitCount++; }
                                else { ack = 1;  okCount++; }
                            }
                            state = S_XFER;
                        }
                    }
                }
                break;
            case S_XFER: {
                n++;
                bool okRead = !isTsel && ack == 1 && rnw;
                if (!isTsel && n >= 9 && n <= 11) {                         // acknowledge, LSB first
                    driveEn = true;  driveVal = ack >> (n - 9) & 1;
                }
                if (n == 12) {
                    if (okRead) {                                           // read: data bit 0 follows the acknowledge
                        rdata = readValue(ap, addr);  rdBuff = rdata;
                        driveEn = true;  driveVal = rdata & 1;
                    } else {
                        driveEn = false;                                    // write or WAIT: the line is released for the turnaround
                    }
                }
                if (okRead) {
                    if (n >= 13 && n <= 43) driveVal = rdata >> (n - 12) & 1;
                    else if (n == 44) driveVal = parity(rdata);             // even parity
                    else if (n == 45) driveEn = false;
                    if (n == 46) { state = S_IDLE;  prevBit = false; }
                } else if (n >= 14 && n <= 45 && (isTsel || ack == 1)) {
                    uint32_t m = 1u << (n - 14);                            // write data, LSB first
                    wdata = s ? wdata | m : wdata & ~m;
                } else if (n == 46 && (isTsel || ack == 1)) {
                    if (s != parity(wdata)) dataParityErrors++;
                    if (isTsel) {
                        tselCount++;
                        selected = wdata == targetId;
                    } else {
                        lastWriteAp = ap;  lastWriteAddr = addr << 2;  lastWriteData = wdata;
                        if (!ap && addr == 1) ctrlStat = wdata;
                        if (!ap && addr == 2) select = wdata;
                    }
                    state = S_IDLE;  prevBit = false;
                }
                if (n == 13 && !isTsel && ack != 1) { state = S_IDLE;  prevBit = false; }
                break;
            }
        }
    }

    uint32_t targetId, dpidr;
    int      waitsLeft;
    int      state = S_ERR, n = 0, ones = 0;
    bool     ready = false, prevBit = false, prevClk = false, first = true;
    uint8_t  req = 0;
    bool     ap = false, rnw = false, isTsel = false;
    unsigned addr = 0, ack = 0;
    uint32_t wdata = 0, rdata = 0;
};

}  // namespace swdmodel
