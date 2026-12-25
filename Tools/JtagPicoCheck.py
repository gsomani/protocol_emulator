#!/usr/bin/env python3
"""JTAG test against the Pico as a JTAG device (Pico/src/bin/JtagTapPio.rs).

  JtagPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load

The FPGA runs Jtag.pio (--load loads it first, with a divider of 8, TCK 0.42 MHz;
see docs/Site/HardwareTests.md#hwT9). The test runs the same script as the simulation testbench
(PioJtag.py scriptPhases): reset, IDCODE, an instruction scan, USER register writes read back one scan
later, BYPASS, a second reset and IDCODE again. It checks every scan result, then compares the Pico's
own counters before and after: the TCK clocks, the instruction and data scans and the bits shifted,
the register values it ended up with.
"""

import re
import sys

from PicoSupport import compareCounters, counterCheckParser, parseCounters, runCounterCheck
from PioJtag import LOAD_ARGS, JtagError, bitsToInt, exchange, scriptPhases, toPrims
from PioLink import LinkError

LINE = re.compile(r"JtagTap: clocks=(\d+) resets=(\d+) irScans=(\d+) drScans=(\d+) irBits=(\d+) drBits=(\d+) "
                  r"lastIr=([0-9a-f]+) user=([0-9a-f]{8}) lastUserWrite=([0-9a-f]{8})")
FIELDS = ("clocks", "resets", "irScans", "drScans", "irBits", "drBits", "lastIr", "user", "lastUserWrite")
DEFAULT_CLK_DIV = 8                     # TCK about 0.42 MHz; the emulator passed down to 2 (1.5 MHz on the 27 MHz build), see docs/Site/HardwareTests.md#hwT9


REGISTERS = ("lastIr", "user", "lastUserWrite")        # register values (hex), compared as they are; the rest are counts


def parsePicoLine(text):
    """The counters of a report line as a dict, or None."""
    return parseCounters(LINE, FIELDS, text, REGISTERS)


def expectedCounts(phases):
    """What the Pico must have counted for a run of the script's phases (the first reset may or may not
    be an entry into Test-Logic-Reset, depending on where the TAP was, so `resets` is a set of values)."""
    clocks = sum(len(c) for c, _ in phases)
    return {"clocks": clocks, "resets": {1, 2}, "irScans": 2, "drScans": 5, "irBits": 8, "drBits": 136,
            "lastIr": 0xF, "user": 0x12345678, "lastUserWrite": 0x12345678}


def checkPico(expected, before, after):
    """Problems found by comparing the Pico's counters before and after the run."""
    return compareCounters(expected, before, after, REGISTERS, REGISTERS)


def runScript(link, phases, userBefore=0):
    """Runs the script; returns (problems, number of scans checked). The script expects the first USER scan to capture
    0, the value of a fresh TAP; `userBefore` is what the USER register holds when the run starts (the Pico keeps it
    between runs), which is what that scan must return instead."""
    problems, checked = [], 0
    for clocks, scans in phases:
        samples = exchange(link, toPrims(clocks))
        for first, length, want in scans:
            if length == 32 and want == 0:
                want = userBefore
            got = bitsToInt(samples[first:first + length])
            checked += 1
            print(f"scan of {length} bit(s): got {got:x} (expected {want:x})")
            if got != want:
                problems.append(f"a {length}-bit scan returned {got:x}, expected {want:x}")
    return problems, checked


def main():
    args = counterCheckParser("JTAG test against the Pico as a JTAG device", "Jtag.pio", DEFAULT_CLK_DIV, "TCK about 0.42 MHz").parse_args()
    phases = scriptPhases()
    return runCounterCheck(args, "Jtag.pio", LOAD_ARGS, "JtagTapPio", parsePicoLine,
                           lambda link, before: runScript(link, phases, before["user"]),
                           lambda before, after: checkPico(expectedCounts(phases), before, after), (LinkError, JtagError),
                           "PASS: {checked} scan(s) returned the right bits, and the Pico counted exactly those clocks, scans and register values")


if __name__ == "__main__":
    sys.exit(main())
