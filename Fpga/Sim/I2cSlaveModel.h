// An I2C slave for the testbench: a 256-byte register file behind a 7-bit address, on an open-drain bus (the
// testbench resolves SDA and SCL as wire-AND with pull-ups; the model only pulls low, sdaLow and sclLow).
//   write: the first byte after the address sets the register pointer, the following bytes are stored there and the
//          pointer advances
//   read:  bytes come from the pointer, which advances; the master's NAK ends it
// stretchNs > 0 holds SCL low that long after the ACK of every byte (clock stretching).
// Counters tell the testbench what happened on the bus, and two timing minima: minStartHold (SDA fall to the next SCL
// fall) and minStopSetup (SCL rise to SDA rise at a stop).
// Called from the testbench's settle() (ClockBench.h) with the time and the bus levels.
#pragma once

#include <cstdint>
#include <functional>

namespace i2cmodel {

class I2cSlaveModel {
public:
    // wakeAt asks the testbench for a step at a time (ClockBench::waker())
    I2cSlaveModel(uint8_t addr, double stretchNs, std::function<void(double)> wakeAt)
        : addr(addr), stretchNs(stretchNs), wakeAt(std::move(wakeAt)) {
        for (int i = 0; i < 256; i++) mem[i] = static_cast<uint8_t>(i * 7 + 3);
    }

    void update(double nowNs, bool sda, bool scl) {
        if (stretching && nowNs + 0.001 >= stretchEndNs) {
            stretching = false;
            sclLow     = false;
        }
        bool sdaFall = prevSda && !sda, sdaRise = !prevSda && sda;
        bool sclFall = prevScl && !scl, sclRise = !prevScl && scl;
        prevSda = sda;
        prevScl = scl;

        if (sdaFall && scl) {                      // start / repeated start: SDA falls while SCL is high
            if (inFrame) repStartCount++; else startCount++;
            inFrame = true;  active = false;  firstByte = true;  readPhase = false;
            tStart = nowNs;  startPending = true;
            gotPointer = false;  bitCnt = 0;  sdaLow = false;  masterNak = false;
        }
        if (sdaRise && scl) {                      // stop: SDA rises while SCL is high
            if (inFrame) {
                stopCount++;
                if (nowNs - tSclRise < minStopSetup) minStopSetup = nowNs - tSclRise;
            }
            inFrame = false;  active = false;  sdaLow = false;
        }
        if (sclRise) {
            tSclRise = nowNs;
            if (inFrame && (firstByte || active)) {
                if (bitCnt < 8) {
                    if (!readPhase) shift = static_cast<uint8_t>(shift << 1 | sda);
                    bitCnt++;
                } else {                           // the ACK clock
                    if (readPhase) {
                        masterNak = sda;
                        if (sda) nakCount++;
                    }
                    bitCnt = 9;
                }
            }
        }
        if (sclFall) {
            if (startPending) {
                if (nowNs - tStart < minStartHold) minStartHold = nowNs - tStart;
                startPending = false;
            }
            if (!stretching && inFrame && (firstByte || active)) clockFall(nowNs);
        }
    }

    uint8_t mem[256];
    bool    sdaLow = false, sclLow = false;      // what the model drives

    // what the testbench checks
    int    startCount = 0, repStartCount = 0, stopCount = 0, nakCount = 0, byteCount = 0;
    double minStartHold = 1.0e9, minStopSetup = 1.0e9;          // ns

private:
    void clockFall(double nowNs) {
        if (bitCnt == 8 && !readPhase) {           // a byte from the master is complete
            byteCount++;
            if (firstByte) {
                firstByte = false;
                if ((shift >> 1) == addr) {
                    active = true;  readPhase = shift & 1;  sdaLow = true;       // ACK
                } else {
                    active = false;                                             // not for us: stay silent
                }
            } else if (!gotPointer) {
                gotPointer = true;  pointer = shift;  sdaLow = true;
            } else {
                mem[pointer++] = shift;  sdaLow = true;
            }
            if (active && stretchNs > 0) {
                sclLow       = true;
                stretching   = true;
                stretchEndNs = nowNs + stretchNs;
                wakeAt(stretchEndNs);
            }
        } else if (bitCnt == 8 && readPhase) {     // last data bit sent: release SDA for the master's ACK
            sdaLow = false;
        } else if (bitCnt == 9) {                  // ACK clock finished
            sdaLow = false;  bitCnt = 0;
            if (readPhase) {
                if (masterNak) {
                    active = false;
                } else {
                    shift = mem[pointer++];  sdaLow = !(shift & 0x80);
                }
            }
        } else if (readPhase && bitCnt != 0) {     // next data bit
            sdaLow = !((shift >> (7 - bitCnt)) & 1);
        }
    }

    uint8_t addr;
    double  stretchNs;
    std::function<void(double)> wakeAt;

    bool    prevSda = true, prevScl = true;
    double  tStart = 0, tSclRise = 0;
    bool    startPending = false;
    bool    active     = false;      // addressed and taking part in the transaction
    bool    inFrame    = false;      // between a start and a stop
    bool    readPhase  = false;      // slave is sending
    bool    gotPointer = false;
    bool    masterNak  = false;
    int     bitCnt     = 0;          // rising SCL edges seen in this byte (9 = the ACK clock)
    uint8_t shift      = 0;
    uint8_t pointer    = 0;
    bool    firstByte  = true;
    bool    stretching = false;      // holding SCL low until stretchEndNs
    double  stretchEndNs = 0;
};

}  // namespace i2cmodel
