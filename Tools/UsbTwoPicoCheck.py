#!/usr/bin/env python3
"""USB low-speed test between the FPGA (host) and the Pico (device) with the host on the FPGA's two engines (Pico/src/bin/UsbDevicePio.rs).

  UsbTwoPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0

Like UsbPicoCheck.py, with the host of PioUsbNrzi.py instead of UsbHost.pio: this script loads UsbHostRx.pio on engine 1 and UsbHostNrzi.pio on
engine 0 (NRZI coding, bit stuffing and the bus reset in the program; the engines share the IRQ flags, and the transmitter wakes the receiver
through flag 0), enumerates the device the way an operating system does and polls the interrupt endpoint, and checks the same things:
  * every descriptor is the one the device has, and the address and configuration were taken;
  * the interrupt reports are 8 bytes, counter, its complement, 55 AA, and the counter goes up by one a poll;
  * the Pico's own counters, from its report line, moved by exactly what the host did: one bus reset, six SETUP requests, the polls
    acknowledged, no packet it could not decode, and as many packets as the Python model of the device sees for the same run.
Wiring and the resistor: docs/Site/HardwareTests.md#hwT11.
"""

import sys

from PioUsbNrzi import TwoEngineUsbHost, loadPair
from UsbPicoCheck import NEW_ADDRESS, POLLS, checkMain, runEnumeration


def runCheck(link, log, picoLog, realTime=True):
    """Enumerates through `link` (the host on the two engines); returns the list of problems. `picoLog` gives the Pico's counters."""
    host = TwoEngineUsbHost(link, log)
    host.realTime = realTime
    return runEnumeration(host, log, picoLog)


def main():
    return checkMain("USB low-speed test: the FPGA as host on two engines, the Pico as device", lambda args: loadPair(args.port, args.baud), TwoEngineUsbHost,
                     f"PASS: enumerated the Pico on two engines (address {NEW_ADDRESS}, configuration 1), {POLLS} reports polled, and its counters moved as the host's did")


if __name__ == "__main__":
    sys.exit(main())
