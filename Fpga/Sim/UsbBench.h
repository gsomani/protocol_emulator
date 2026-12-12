// The USB low-speed bus of the USB testbenches (PioUsbTb, PioUsbNrziTb, PioUsbTwoTb, PioUsbNrziRxTb, PioUsbCrcTb,
// PioCrcHwTb): PioLoadCoreDut with three pads, built with N_PADS=3 and PULL_DOWN=3. D+ is pad 1, with the host's
// 15 kohm pull-down; D- is pad 2, with the device's 1.5 kohm pull-up, so the bus idles as J (D+ low, D- high) when
// nobody drives. Pad 0 is not used (pulled down). The device (usbmodel::Wire, UsbDeviceModel.h) drives D+ and D-
// together through deviceDrives().
#pragma once

#include "HostLink.h"

// the engine's clock divider of the USB programs (the Makefile's usbClkDiv): they count 18 engine cycles a bit, which is
// 27 MHz; the ASIC's 30 MHz is divided by 30/27, to 1/256, so a bit is 19.97 clocks and an edge is late by up to one clock
#ifdef ASIC_TARGET
constexpr double USB_CLK_DIV = 1.109375;
#else
constexpr double USB_CLK_DIV = 1.0;
#endif

template <class Model>
class UsbBench : public LoadCoreBench<Model> {
public:
    using LoadCoreBench<Model>::LoadCoreBench;

    bool dpLine() const { return (this->dut.busValue >> 1) & 1; }
    bool dmLine() const { return (this->dut.busValue >> 2) & 1; }
    bool hostDriving() const { return (this->dut.hostOe & 6) != 0; }
    bool contention() const { return hostDriving() && (this->dut.devOe & 6) != 0; }

    void deviceDrives(bool oe, bool dp, bool dm) {
        this->dut.devOe  = oe ? 6 : 0;
        this->dut.devOut = static_cast<uint8_t>(dp << 1 | dm << 2);
    }
};
