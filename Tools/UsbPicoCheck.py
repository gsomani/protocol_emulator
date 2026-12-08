#!/usr/bin/env python3
"""USB low-speed test between the FPGA (host) and the Pico (device) on the loadable-engine bitstream (Pico/src/bin/UsbDevicePio.rs).

  UsbPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0

The FPGA runs UsbHost.pio (loaded by this script; D+ is pad 1, D- pad 2, wired to the Pico's GP18 and GP19, with the pull-down
and pull-up resistors of docs/HardwareTests.md 10.14). The script enumerates the device the way an operating system does (bus
reset, the device descriptor, SET_ADDRESS, the device and configuration descriptors, SET_CONFIGURATION) and polls the interrupt
endpoint, and checks:
  * every descriptor is the one the device has, and the address and configuration were taken;
  * the interrupt reports are 8 bytes, counter, its complement, 55 AA, and the counter goes up by one a poll;
  * the Pico's own counters, from its report line, moved by exactly what the host did: one bus reset, six SETUP requests, the
    polls acknowledged, no packet it could not decode, and as many packets as the Python model of the device sees for the same run.
"""

import argparse
import re
import sys

from PicoSupport import ReportLog, loadProgram
from PioLink import Link, LinkError
from PioUsb import LOAD_ARGS, RecordingLink, UsbError, UsbHost
from UsbDeviceModel import CONFIG_DESCRIPTOR, DEVICE_DESCRIPTOR, UsbDevice

LINE = re.compile(r"UsbDevicePio: packets=(\d+) bad=(\d+) resets=(\d+) setups=(\d+) reports=(\d+) address=(\d+) config=(\d+)")
FIELDS = ("packets", "bad", "resets", "setups", "reports", "address", "config")
POLLS = 4
NEW_ADDRESS = 5
SETUP_REQUESTS = 6      # GET_DESCRIPTOR x4, SET_ADDRESS, SET_CONFIGURATION


def parsePicoLine(text):
    """The counters of a report line as a dict, or None."""
    found = LINE.search(text)
    if not found:
        return None
    return dict(zip(FIELDS, (int(g) for g in found.groups()), strict=True))


class CountingDevice(UsbDevice):
    """The Python device, counting the packets it was given: what the Pico's `packets` counter must show for the same run."""

    def __init__(self):
        super().__init__()
        self.handled = 0

    def handle(self, packet):
        self.handled += 1
        return super().handle(packet)


def expectedPackets(polls):
    """How many packets the device is handed in one enumeration, from the model."""
    device = CountingDevice()
    host = UsbHost(RecordingLink(device))
    host.RESET_US = 0
    host.enumerate(newAddress=NEW_ADDRESS, polls=polls)
    return device.handled


def checkDescriptors(found):
    problems = []
    if found["deviceHead"] != DEVICE_DESCRIPTOR[:8]:
        problems.append(f"the first 8 bytes of the device descriptor were {found['deviceHead'].hex()}")
    if found["device"] != DEVICE_DESCRIPTOR:
        problems.append(f"the device descriptor was {found['device'].hex()}")
    if found["config"] != CONFIG_DESCRIPTOR:
        problems.append(f"the configuration descriptor was {found['config'].hex()}")
    return problems


def checkReports(reports):
    """The interrupt reports: 8 bytes each, counter and its complement, 55 AA, and the counter one higher a poll."""
    problems = []
    for index, report in enumerate(reports):
        if report is None or len(report) != 8:
            problems.append(f"report {index} was {report!r}")
            continue
        if report[1] != (~report[0] & 0xFF) or report[2:4] != b"\x55\xaa" or any(report[4:]):
            problems.append(f"report {index} has the wrong pattern: {report.hex()}")
        if index and reports[index - 1] is not None and report[0] != (reports[index - 1][0] + 1) & 0xFF:
            problems.append(f"report {index} counted {report[0]} after {reports[index - 1][0]}")
    return problems


def checkPico(before, after, polls, extraPackets=0, extraSetups=0):
    """Problems found by comparing the Pico's counters before and after the run. A transaction the host had to repeat is
    counted again by the device (extraPackets, extraSetups: what the retries sent)."""
    problems = []
    delta = {name: after[name] - before[name] for name in ("packets", "bad", "resets", "setups", "reports")}
    expected = {"packets": expectedPackets(polls) + extraPackets, "bad": 0, "resets": 1,
                "setups": SETUP_REQUESTS + extraSetups, "reports": polls}
    for name, want in expected.items():
        if delta[name] != want:
            problems.append(f"the Pico's {name} moved by {delta[name]}, expected {want}")
    if (after["address"], after["config"]) != (NEW_ADDRESS, 1):
        problems.append(f"the Pico ended with address {after['address']} and configuration {after['config']}, expected {NEW_ADDRESS} and 1")
    return problems


NO_PICO = "no report line from the Pico: is UsbDevicePio running and the port right?"


def runEnumeration(host, log, picoLog, before=None):
    """Enumerates the Pico with `host` (any of the USB hosts); returns the list of problems. `picoLog` gives the Pico's counters;
    `before` is what they were before the run (read here when not given; a check that resets the bus first reads them before that)."""
    if before is None:
        before = picoLog.latest(1.0)
        if before is None:
            return [NO_PICO]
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


def runCheck(link, log, picoLog):
    """Enumerates through `link` with UsbHost.pio's host; returns the list of problems."""
    return runEnumeration(UsbHost(link, log), log, picoLog)


def checkMain(description, load, makeHost, passText, resetsBus=False):
    """The command line of the USB board checks (--port, --pico, --baud): load(args) loads the FPGA's programs, then
    makeHost(link, log) enumerates the Pico. With resetsBus the Pico's counters are read before load, which resets the bus."""
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    args = parser.parse_args()

    picoLog = ReportLog(args.pico, parsePicoLine)
    try:
        before = None
        if resetsBus:
            before = picoLog.latest(1.0)
            if before is None:
                sys.exit(f"error: {NO_PICO}")
        try:
            load(args)
            with Link.open(args.port, args.baud) as link:
                problems = runEnumeration(makeHost(link, print), print, picoLog, before)
        except LinkError as error:
            sys.exit(f"error: {error}")
    finally:
        picoLog.close()
    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print(passText)
    return 0


def main():
    return checkMain("USB low-speed test: the FPGA as host, the Pico as device",
                     lambda args: loadProgram("UsbHost.pio", args.port, LOAD_ARGS), UsbHost,
                     f"PASS: enumerated the Pico (address {NEW_ADDRESS}, configuration 1), {POLLS} reports polled, and its counters moved as the host's did")


if __name__ == "__main__":
    sys.exit(main())
