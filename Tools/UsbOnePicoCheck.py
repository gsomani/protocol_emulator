#!/usr/bin/env python3
"""USB low-speed test between the FPGA (host) and the Pico (device) with the host in ONE engine (UsbHostNrziRx.pio: 42 words, relative jumps).

  UsbOnePicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0

UsbHostNrziRx.pio has no bus reset, and the Pico must start from its reset state (address 0), so the script first resets the bus with the two-engine transmitter
(UsbHostNrzi.pio, which has the reset), then loads UsbHostNrziRx.pio on engine 0 and enumerates with NrziUsbHost, and checks what UsbTwoPicoCheck.py checks:
the descriptors, the interrupt reports counting up, and the Pico's own counters (six SETUP requests, the polls acknowledged, no packet it could not decode).
This is the test of the 64-word program memory and the relative jumps (config byte 2, bit 5) on the board. Wiring and the resistor: docs/HardwareTests.md 10.17.
"""

import argparse
import sys
import time

from PicoSupport import ReportLog, loadProgram
from PioLink import Link, LinkError
from PioUsb import UsbError
from PioUsbNrzi import NrziUsbHost, TwoEngineUsbHost, loadPair
from UsbPicoCheck import NEW_ADDRESS, POLLS, checkDescriptors, checkPico, checkReports, parsePicoLine

# the load frame of UsbHostNrziRx.pio (the same as the Makefile's usbNrziRxLoadArgs)
ONE_ENGINE_LOAD_ARGS = ("--clkDiv 1 --inBase 1 --jmpPin 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 "
                        "--inShift right --outShift right --autoPush 32 --autoPull 8 --pinsOutInit 0x4 --pinsDirInit 0x0")


def resetBus(port, baud, log):
    """A bus reset from the two-engine transmitter, so that the device is at address 0 whatever the earlier run left."""
    loadPair(port)
    with Link.open(port, baud) as link:
        TwoEngineUsbHost(link, log).reset()


def runCheck(link, log, picoLog, before):
    """Enumerates through `link` (the host in one engine); returns the list of problems. `before` is the Pico's counters from before the bus reset."""
    host = NrziUsbHost(link, log)
    try:
        found = host.enumerate(newAddress=NEW_ADDRESS, polls=POLLS)
    except UsbError as error:
        return [f"enumeration failed: {error}"]
    problems = checkDescriptors(found) + checkReports(found["reports"])
    after = picoLog.latest(1.0)
    if after is None:
        return problems + ["no report line from the Pico after the run"]
    if host.retries:
        log(f"note: {host.retries} transaction(s) needed a retry")
    return problems + checkPico(before, after, POLLS, host.retryPackets, host.retrySetups)


def main():
    parser = argparse.ArgumentParser(description="USB low-speed test: the FPGA as host in one engine (64-word memory, relative jumps), the Pico as device")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    args = parser.parse_args()

    picoLog = ReportLog(args.pico, parsePicoLine)
    try:
        before = picoLog.latest(1.0)
        if before is None:
            sys.exit("error: no report line from the Pico: is UsbDevicePio running and the port right?")
        try:
            resetBus(args.port, args.baud, print)
            time.sleep(0.05)
            loadProgram("UsbHostNrziRx.pio", args.port, ONE_ENGINE_LOAD_ARGS)
            with Link.open(args.port, args.baud) as link:
                problems = runCheck(link, print, picoLog, before)
        except LinkError as error:
            sys.exit(f"error: {error}")
    finally:
        picoLog.close()
    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print(f"PASS: enumerated the Pico with the host in one engine (42 words, relative jumps): address {NEW_ADDRESS}, configuration 1, {POLLS} reports polled, and its counters moved as the host's did")
    return 0


if __name__ == "__main__":
    sys.exit(main())
