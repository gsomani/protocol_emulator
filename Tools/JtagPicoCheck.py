#!/usr/bin/env python3
"""JTAG test against the Pico as a JTAG device (Pico/src/bin/JtagTap.rs).

  JtagPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load

The FPGA runs Jtag.pio (--load loads it first, with a slow clock because the Pico bit-bangs the TAP;
see docs/HardwareTests.md 10.14). The test runs the same script as the simulation testbench
(PioJtag.py scriptPhases): reset, IDCODE, an instruction scan, USER register writes read back one scan
later, BYPASS, a second reset and IDCODE again. It checks every scan result, then compares the Pico's
own counters before and after: the TCK clocks, the instruction and data scans and the bits shifted,
the register values it ended up with.
"""

import argparse
import re
import sys
import time

from PicoSupport import PicoSerial, loadProgram
from PioJtag import LOAD_ARGS, JtagError, bitsToInt, exchange, scriptPhases, toPrims
from PioLink import Link, LinkError

LINE = re.compile(r"JtagTap: clocks=(\d+) resets=(\d+) irScans=(\d+) drScans=(\d+) irBits=(\d+) drBits=(\d+) "
                  r"lastIr=([0-9a-f]+) user=([0-9a-f]{8}) lastUserWrite=([0-9a-f]{8})")
FIELDS = ("clocks", "resets", "irScans", "drScans", "irBits", "drBits", "lastIr", "user", "lastUserWrite")
DEFAULT_CLK_DIV = 512                   # TCK about 6.6 kHz: the software emulator (JtagTap) answers a falling edge within about two PIO cycles
PIO_CLK_DIV = 8                         # TCK about 0.42 MHz: the PIO emulator (JtagTapPio) answers within nanoseconds


def parsePicoLine(text):
    """The counters of a report line as a dict, or None."""
    found = LINE.search(text)
    if not found:
        return None
    values = [int(g) for g in found.groups()[:6]] + [int(g, 16) for g in found.groups()[6:]]
    return dict(zip(FIELDS, values, strict=True))


def expectedCounts(phases):
    """What the Pico must have counted for a run of the script's phases (the first reset may or may not
    be an entry into Test-Logic-Reset, depending on where the TAP was, so `resets` is a set of values)."""
    clocks = sum(len(c) for c, _ in phases)
    return {"clocks": clocks, "resets": {1, 2}, "irScans": 2, "drScans": 5, "irBits": 8, "drBits": 136,
            "lastIr": 0xF, "user": 0x12345678, "lastUserWrite": 0x12345678}


def checkPico(expected, before, after):
    """Problems found by comparing the Pico's counters before and after the run."""
    problems = []
    for name, want in expected.items():
        got = after[name] if name in ("lastIr", "user", "lastUserWrite") else after[name] - before[name]
        ok = got in want if isinstance(want, set) else got == want
        if not ok:
            shown = " or ".join(str(w) for w in sorted(want)) if isinstance(want, set) else (f"{want:x}" if name in ("lastIr", "user", "lastUserWrite") else str(want))
            problems.append(f"the Pico's {name}: {got if name not in ('lastIr', 'user', 'lastUserWrite') else format(got, 'x')}, expected {shown}")
    return problems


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


class PicoLog(PicoSerial):
    """Reads the Pico's report lines from its USB serial port."""

    def latest(self, settleSeconds=0.6):
        """The newest report line, from lines the Pico printed after this call: the input buffer holds the lines printed
        while nobody was reading (a scan takes seconds, five lines a second pile up), and the newest of those can be older
        than the counters it must be compared with, so it is thrown away first."""
        self.port.reset_input_buffer()
        self.text = ""
        deadline = time.monotonic() + settleSeconds
        while time.monotonic() < deadline:
            self.readMore()
        best = None
        for line in self.text.splitlines():
            parsed = parsePicoLine(line)
            if parsed:
                best = parsed
        return best


def main():
    parser = argparse.ArgumentParser(description="JTAG test against the Pico as a JTAG device")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--load", action="store_true", help="load Jtag.pio into the FPGA first")
    parser.add_argument("--pio", action="store_true",
                        help=f"the Pico runs JtagTapPio (the pins in PIO): load with divider {PIO_CLK_DIV} (TCK about 0.42 MHz) instead of {DEFAULT_CLK_DIV}")
    parser.add_argument("--clkDiv", type=int, default=None,
                        help=f"clock divider for --load (default {DEFAULT_CLK_DIV}: TCK about 6.6 kHz, for JtagTap, which bit-bangs the TAP; "
                             f"{PIO_CLK_DIV} with --pio)")
    args = parser.parse_args()

    log = PicoLog(args.pico)
    try:
        if args.load:
            clkDiv = args.clkDiv or (PIO_CLK_DIV if args.pio else DEFAULT_CLK_DIV)
            loadProgram("Jtag.pio", args.port, LOAD_ARGS.replace("--clkDiv 2", f"--clkDiv {clkDiv}"))
        before = log.latest(1.0)       # after the load: the pads switching on may have clocked the Pico
        if before is None:
            sys.exit("no report line from the Pico: is JtagTap running and the port right?")
        phases = scriptPhases()
        try:
            with Link.open(args.port, args.baud) as link:
                problems, checked = runScript(link, phases, before["user"])
        except (LinkError, JtagError) as error:
            sys.exit(f"error: {error}")
        after = log.latest()
    finally:
        log.close()

    if after is None:
        problems.append("no report line from the Pico after the test")
    else:
        problems += checkPico(expectedCounts(phases), before, after)
    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print(f"PASS: {checked} scan(s) returned the right bits, and the Pico counted exactly those clocks, scans and register values")
    return 0


if __name__ == "__main__":
    sys.exit(main())
