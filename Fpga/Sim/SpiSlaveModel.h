// A SPI slave for the testbench, 32-bit message, MSB first, CPOL 0.
//   CPHA 0: MISO is valid before the first rising edge and changes on falling edges; MOSI is sampled on rising edges.
//   CPHA 1: MISO changes on rising edges; MOSI is sampled on falling edges.
// tx[31:24] is sent first; the received bits land in rx the same way. Chip select (active low) restarts the message.
// Called from the testbench's settle() (ClockBench.h) with the bus; it returns its MISO level.
#pragma once

#include <cstdint>

namespace spimodel {

class SpiSlaveModel {
public:
    SpiSlaveModel(int cpha, uint32_t tx) : cpha(cpha), tx(tx) {}

    bool update(bool csN, bool sck, bool mosi) {
        if (csN) {
            nRise = 0;
            nFall = 0;
        } else if (sck && !prevSck) {
            if (cpha == 0) setRx(nRise, mosi);
            nRise = (nRise + 1) & 63;
        } else if (!sck && prevSck) {
            if (cpha == 1) setRx(nFall, mosi);
            nFall = (nFall + 1) & 63;
        }
        prevSck = sck;
        int txIdx = cpha == 0 ? nFall : (nRise - 1) & 63;       // the bit on MISO now
        if (csN || txIdx > 31 || (cpha == 1 && nRise == 0)) return false;
        return (tx >> (31 - txIdx)) & 1;
    }

    uint32_t rx = 0;      // what came in on MOSI

private:
    void setRx(int n, bool v) {
        uint32_t m = 1u << (31 - (n & 31));
        rx = v ? rx | m : rx & ~m;
    }

    int      cpha;
    uint32_t tx;
    int      nRise   = 0;      // edges since chip select fell (6 bits, like the SystemVerilog model's counters)
    int      nFall   = 0;
    bool     prevSck = false;
};

}  // namespace spimodel
