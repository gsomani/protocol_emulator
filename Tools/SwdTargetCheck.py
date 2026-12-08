#!/usr/bin/env python3
"""SWD test against the Pico as an SWD debug port (Pico/src/bin/SwdTargetPio.rs).

  SwdTargetCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load

The FPGA runs Swd.pio (--load loads it first; see docs/HardwareTests.md 10.12), SWCLK is pad 0 and SWDIO pad 1,
wired to the Pico's GP16 and GP18. The test runs the script of the simulation testbench (PioSwd.py scriptPhases):
line reset, JTAG-to-SWD, line reset, TARGETSEL, a DPIDR read that gets WAIT first and then OK, a CTRL/STAT write and
read-back, a SELECT write. It checks every word that comes back, then compares the Pico's own counters before and
after: the clocks, line resets, requests, WAIT and OK answers, data parity errors, and the register values it ended
up with. (SwdPicoCheck.py is the test against a real debug port; it passes against this target too.)
"""

import argparse
import re
import sys

from PicoSupport import ReportLog, loadProgram
from PioLink import Link, LinkError
from PioSwd import LOAD_ARGS, SwdError, exchange, scriptPhases

LINE = re.compile(r"SwdTarget: clocks=(\d+) resets=(\d+) badRequests=(\d+) tsels=(\d+) selected=(\d) requests=(\d+) "
                  r"waits=(\d+) oks=(\d+) dataParityErrors=(\d+) ctrlStat=([0-9a-f]{8}) select=([0-9a-f]{8}) "
                  r"lastWriteData=([0-9a-f]{8})")
FIELDS = ("clocks", "resets", "badRequests", "tsels", "selected", "requests", "waits", "oks", "dataParityErrors",
          "ctrlStat", "select", "lastWriteData")
HEX_FIELDS = ("ctrlStat", "select", "lastWriteData")
DEFAULT_CLK_DIV = 4                     # SWCLK about 0.75 MHz; the simulation runs the master at this divider too
TARGET_ID = 0x01002927
DPIDR = 0x0BC12477

# the words the script gets back, in order (the same list as Fpga/Sim/SwdScript.h; see PioSwd.py scriptPhases)
EXPECTED_WORDS = [
    0xF0000000, 0x80000000,     # TARGETSEL: ack phase and one more turnaround read a floating (high) line
    0x50000000,                 # DPIDR request: turnaround 1, ACK = WAIT (010)
    0x80000000,                 # abort: the turnaround
    0x30000000,                 # DPIDR request again: ACK = OK (001)
    DPIDR, 0x80000000,          # the IDCODE; its parity (0) and the turnaround
    0x30000000,                 # CTRL/STAT write request: OK
    0x80000000,                 # turnaround before the data
    0x30000000,                 # CTRL/STAT read request: OK
    0xF0000000, 0x80000000,     # 50000000 plus the two acknowledge bits; parity (0) and turnaround
    0x30000000,                 # SELECT write request: OK
    0x80000000,                 # turnaround
]


# The turnaround clock after a read's data is the second bit of READ(2) (bit 31 of the word): nobody drives it, and the
# simulation's ideal pull-up makes it read 1. On a board the target has just released the line (a parity bit of 0 leaves
# it low) and the weak pull-ups raise it over microseconds, so at SWCLK 1.5 MHz it can still read 0 when the master
# samples it 0.2 us after the release. A real host ignores that bit, so the check does too; the parity bit stays checked.
TURNAROUND_BIT = 0x80000000
IGNORE_TURNAROUND = {6: TURNAROUND_BIT, 11: TURNAROUND_BIT}      # indexes into EXPECTED_WORDS (the READ(2) tails)


def parsePicoLine(text):
    """The counters of a report line as a dict, or None."""
    found = LINE.search(text)
    if not found:
        return None
    values = [int(g, 16) if name in HEX_FIELDS else int(g) for name, g in zip(FIELDS, found.groups(), strict=True)]
    return dict(zip(FIELDS, values, strict=True))


def expectedCounts(phases):
    """What the Pico must have counted for a run of the script's phases. `badRequests` is a set: the select
    sequence looks like one bad request, and a target that is idle after an earlier run reads the first 1 of the
    line reset as a start bit, a second one."""
    clocks = sum(p.bits for phase in phases for p in phase)
    return {"clocks": clocks, "resets": 2, "badRequests": {1, 2}, "tsels": 1, "requests": 6, "waits": 1, "oks": 4,
            "dataParityErrors": 0, "selected": 1, "ctrlStat": 0x50000000, "select": 0x10, "lastWriteData": 0x10}


def checkPico(expected, before, after):
    """Problems found by comparing the Pico's counters before and after the run."""
    problems = []
    for name, want in expected.items():
        absolute = name in ("selected", "ctrlStat", "select", "lastWriteData")
        got = after[name] if absolute else after[name] - before[name]
        ok = got in want if isinstance(want, set) else got == want
        if not ok:
            fmt = (lambda v: f"{v:x}") if name in HEX_FIELDS else str
            shown = " or ".join(fmt(w) for w in sorted(want)) if isinstance(want, set) else fmt(want)
            problems.append(f"the Pico's {name}: {fmt(got)}, expected {shown}")
    return problems


def runScript(link, phases):
    """Runs the script; returns (problems, number of words checked)."""
    words = []
    for phase in phases:
        words += exchange(link, phase)
    problems = []
    if len(words) != len(EXPECTED_WORDS):
        problems.append(f"{len(words)} words came back, {len(EXPECTED_WORDS)} were expected")
    for index, (got, want) in enumerate(zip(words, EXPECTED_WORDS)):
        ignore = IGNORE_TURNAROUND.get(index, 0)
        note = " (turnaround bit ignored)" if ignore else ""
        print(f"word {index}: got {got:08x} (expected {want:08x}){note}")
        if (got & ~ignore) != (want & ~ignore):
            problems.append(f"word {index} was {got:08x}, expected {want:08x}")
    return problems, len(words)


def main():
    parser = argparse.ArgumentParser(description="SWD test against the Pico as a debug port")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--load", action="store_true", help="load Swd.pio into the FPGA first")
    parser.add_argument("--clkDiv", type=int, default=DEFAULT_CLK_DIV,
                        help=f"clock divider for --load (default {DEFAULT_CLK_DIV}: SWCLK about 0.75 MHz; 2 gives 1.5 MHz)")
    args = parser.parse_args()

    log = ReportLog(args.pico, parsePicoLine)
    try:
        if args.load:
            loadProgram("Swd.pio", args.port, LOAD_ARGS.replace("--clkDiv 2", f"--clkDiv {args.clkDiv}"))
        before = log.latest(1.0)       # after the load: the pads switching on may have clocked the Pico
        if before is None:
            sys.exit("no report line from the Pico: is SwdTargetPio running and the port right?")
        phases = scriptPhases(TARGET_ID)
        try:
            with Link.open(args.port, args.baud) as link:
                problems, checked = runScript(link, phases)
        except (LinkError, SwdError) as error:
            sys.exit(f"error: {error}")
        after = log.latest()
    finally:
        log.close()

    if after is None:
        problems.append("no report line from the Pico after the test")
    else:
        problems += checkPico(expectedCounts(phases), before, after)
    if problems:
        if after is not None:
            print(f"counters before: {before}\ncounters after:  {after}")
        print("FAIL: " + "; ".join(problems))
        return 1
    print(f"PASS: {checked} word(s) came back right, and the Pico counted exactly those clocks, requests and register values")
    return 0


if __name__ == "__main__":
    sys.exit(main())
