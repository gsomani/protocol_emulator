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
Wiring and the resistor: docs/HardwareTests.md 10.17.
"""

import argparse
import sys

from PicoSupport import ReportLog
from PioLink import Link, LinkError
from PioUsb import UsbError
from PioUsbNrzi import TwoEngineUsbHost, loadPair
from UsbPicoCheck import NEW_ADDRESS, POLLS, checkDescriptors, checkPico, checkReports, parsePicoLine


def runCheck(link, log, picoLog, realTime=True):
    """Enumerates through `link` (the host on the two engines); returns the list of problems. `picoLog` gives the Pico's counters."""
    before = picoLog.latest(1.0)
    if before is None:
        return ["no report line from the Pico: is UsbDevicePio running and the port right?"]
    host = TwoEngineUsbHost(link, log)
    host.realTime = realTime
    try:
        found = host.enumerate(newAddress=NEW_ADDRESS, polls=POLLS)
    except UsbError as error:
        return [f"enumeration failed: {error}"]
    problems = checkDescriptors(found) + checkReports(found["reports"])
    after = picoLog.latest(1.0)
    if after is None:
        return problems + ["no report line from the Pico after the run"]
    if host.retries:
        log(f"note: {host.retries} transaction(s) needed a retry (the device answered late or not at all the first time)")
    return problems + checkPico(before, after, POLLS, host.retryPackets, host.retrySetups)


def main():
    parser = argparse.ArgumentParser(description="USB low-speed test: the FPGA as host on two engines, the Pico as device")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    args = parser.parse_args()

    picoLog = ReportLog(args.pico, parsePicoLine)
    try:
        loadPair(args.port)
        try:
            with Link.open(args.port, args.baud) as link:
                problems = runCheck(link, print, picoLog)
        except LinkError as error:
            sys.exit(f"error: {error}")
    finally:
        picoLog.close()
    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print(f"PASS: enumerated the Pico on two engines (address {NEW_ADDRESS}, configuration 1), {POLLS} reports polled, and its counters moved as the host's did")
    return 0


if __name__ == "__main__":
    sys.exit(main())
