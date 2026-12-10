#!/usr/bin/env python3
"""USB low-speed test between the FPGA (host) and the Pico (device) with the CRC16 of every data packet computed IN the engine (UsbHostNrziCrc.pio, the CRC unit).

  UsbCrcPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0

The host sends the data bytes of a packet and the engine feeds them through its CRC-16/USB unit and appends the two CRC bytes (docs/Site/Engine.md#extensions); the Pico checks the CRC
of every data packet it gets (SETUP packets carry 8 bytes) and counts one it cannot decode as bad. UsbHostNrziCrc.pio has no bus reset, and the Pico must start from its reset
state (address 0), so the script first resets the bus with the two-engine transmitter (UsbHostNrzi.pio) and loads the receiver UsbHostRx.pio on engine 1, then loads UsbHostNrziCrc.pio on
engine 0 and enumerates with CrcUsbHost, and checks what UsbTwoPicoCheck.py checks: the descriptors, the reports counting up, and the Pico's own counters (six SETUP requests, the
polls acknowledged, no packet it could not decode). Wiring and the resistor: docs/Site/HardwareTests.md#hwT11.
"""

import sys
import time

from PicoSupport import loadProgram
from PioUsbNrzi import CRC_LOAD_ARGS, CrcUsbHost, resetBus
from UsbPicoCheck import NEW_ADDRESS, POLLS, checkMain


def load(args):
    """Resets the bus with the two-engine transmitter, then loads UsbHostNrziCrc.pio on engine 0."""
    resetBus(args.port, args.baud, print)
    time.sleep(0.05)
    loadProgram("UsbHostNrziCrc.pio", args.port, CRC_LOAD_ARGS)


def main():
    return checkMain("USB low-speed test: the FPGA as host with the CRC16 computed in the engine, the Pico as device", load, CrcUsbHost,
                     f"PASS: enumerated the Pico with the CRC16 of every data packet computed by the engine (UsbHostNrziCrc.pio, 43 words): address {NEW_ADDRESS}, configuration 1, {POLLS} reports polled, and its counters moved as the host's did", resetsBus=True)


if __name__ == "__main__":
    sys.exit(main())
