#!/usr/bin/env python3
"""USB low-speed test between the FPGA (host) and the Pico (device) with the host in ONE engine (UsbHostNrziRx.pio: 42 words, relative jumps).

  UsbOnePicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0

UsbHostNrziRx.pio has no bus reset, and the Pico must start from its reset state (address 0), so the script first resets the bus with the two-engine transmitter
(UsbHostNrzi.pio, which has the reset), then loads UsbHostNrziRx.pio on engine 0 and enumerates with NrziUsbHost, and checks what UsbTwoPicoCheck.py checks:
the descriptors, the interrupt reports counting up, and the Pico's own counters (six SETUP requests, the polls acknowledged, no packet it could not decode).
This is the test of the 64-word program memory and the relative jumps (config byte 2, bit 5) on the board. Wiring and the resistor: docs/Site/HardwareTests.md#hwT11.
"""

import sys
import time

from PicoSupport import loadProgram
from PioUsbNrzi import ONE_ENGINE_LOAD_ARGS, NrziUsbHost, resetBus
from UsbPicoCheck import NEW_ADDRESS, POLLS, checkMain


def load(args):
    """Resets the bus with the two-engine transmitter, then loads UsbHostNrziRx.pio on engine 0."""
    resetBus(args.port, args.baud, print)
    time.sleep(0.05)
    loadProgram("UsbHostNrziRx.pio", args.port, ONE_ENGINE_LOAD_ARGS)


def main():
    return checkMain("USB low-speed test: the FPGA as host in one engine (64-word memory, relative jumps), the Pico as device", load, NrziUsbHost,
                     f"PASS: enumerated the Pico with the host in one engine (42 words, relative jumps): address {NEW_ADDRESS}, configuration 1, {POLLS} reports polled, and its counters moved as the host's did", resetsBus=True)


if __name__ == "__main__":
    sys.exit(main())
