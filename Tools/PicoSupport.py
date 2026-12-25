"""What the Pico check scripts have in common: reading the Pico's USB serial port and its report lines, comparing its
counters, loading a PIO program into the FPGA, and the run of a counter check (the script against the Pico's counters)."""

import argparse
import re
import subprocess
import sys
from pathlib import Path
from PioFrame import LINK_BAUD

TOOLS = Path(__file__).resolve().parent
PROGRAM_DIR = TOOLS.parent / "Pico" / "src" / "PioPrograms"


def openPicoPort(portName):
    """The Pico's USB serial port; reads return after 0.2 s at most."""
    import serial
    return serial.serial_for_url(portName, baudrate=115200, timeout=0.2)


class PicoSerial:
    """Collects the text the Pico prints, keeping the last `keep` characters."""

    def __init__(self, portName, keep=2000):
        self.port = openPicoPort(portName)
        self.text = ""
        self.keep = keep

    def readMore(self, size=512):
        self.text = (self.text + self.port.read(size).decode(errors="replace"))[-self.keep:]

    def close(self):
        self.port.close()


def loadProgram(programFile, port, loadArgs, dryRun=None, baud=None):
    """Loads Pico/src/PioPrograms/<programFile> into the FPGA with PioLoad.py (with dryRun: writes the load frame to that
    file instead; baud: the link's, PioLoad.py's default when None); exits with its message on failure."""
    target = ["--dry-run", dryRun] if dryRun else ["--port", port]
    if baud is not None:
        target += ["--baud", str(baud)]
    command = [sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAM_DIR / programFile)] + target + loadArgs.split()
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        sys.exit(f"loading {programFile} failed: {result.stderr.strip() or result.stdout.strip()}")


def withClkDiv(loadArgs, clkDiv):
    """PioLoad.py arguments with the clock divider replaced (unchanged when clkDiv is None)."""
    if clkDiv is None:
        return loadArgs
    replaced, count = re.subn(r"--clkDiv \S+", f"--clkDiv {clkDiv}", loadArgs)
    if count != 1:
        raise ValueError(f"no single --clkDiv in {loadArgs!r}")
    return replaced


def parseCounters(pattern, fields, text, hexFields=()):
    """The counters of a report line (the groups of `pattern`, named by `fields`; those in hexFields are hex) as a dict, or None."""
    found = pattern.search(text)
    if not found:
        return None
    return {name: int(g, 16 if name in hexFields else 10) for name, g in zip(fields, found.groups(), strict=True)}


def compareCounters(expected, before, after, absolute=(), hexFields=()):
    """Problems found by comparing the Pico's counters with `expected`: a counter moved by the wanted amount (after - before), or,
    for those in `absolute` (register values), ended at it. A wanted value may be a set of the values allowed."""
    problems = []
    fmt = lambda name, v: f"{v:x}" if name in hexFields else str(v)
    for name, want in expected.items():
        got = after[name] if name in absolute else after[name] - before[name]
        if not (got in want if isinstance(want, set) else got == want):
            shown = " or ".join(fmt(name, w) for w in sorted(want)) if isinstance(want, set) else fmt(name, want)
            problems.append(f"the Pico's {name}: {fmt(name, got)}, expected {shown}")
    return problems


class ReportLog(PicoSerial):
    """Reads the Pico's report lines from its USB serial port; `parse` turns a line into the counters (or None)."""

    def __init__(self, portName, parse):
        super().__init__(portName)
        self.parse = parse

    def latest(self, settleSeconds=0.6, patienceSeconds=2.0):
        """The counters of the Pico's newest report line once they have settled: lines printed after this call, read for
        at least `settleSeconds`, until the last two parsed lines are identical (the Pico publishes its counters when the
        bus has been idle, so equal consecutive lines mean nothing is running) or `patienceSeconds` more have passed.
        The input buffer is thrown away first: it holds lines printed while nobody was reading (a scan takes seconds,
        five lines a second pile up, and the Pico's own 1 KB log pipe keeps the oldest of them), and the newest of
        those can be older than the counters they must be compared with."""
        import time
        self.port.reset_input_buffer()
        self.text = ""
        start = time.monotonic()
        parsed = []
        while True:
            self.readMore()
            parsed = [p for p in (self.parse(line) for line in self.text.splitlines()) if p]
            elapsed = time.monotonic() - start
            if elapsed >= settleSeconds and len(parsed) >= 2 and parsed[-1] == parsed[-2]:
                break
            if elapsed >= settleSeconds + patienceSeconds:
                break
        return parsed[-1] if parsed else None


def counterCheckParser(description, programFile, defaultClkDiv, clockNote):
    """The arguments of a counter check: the FPGA and Pico ports, the baud rate, and --load/--clkDiv for `programFile`
    (`clockNote`: what the default divider gives, for the help)."""
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=LINK_BAUD)
    parser.add_argument("--load", action="store_true", help=f"load {programFile} into the FPGA first")
    parser.add_argument("--clkDiv", type=int, default=defaultClkDiv,
                        help=f"clock divider for --load (default {defaultClkDiv}: {clockNote}; 2 gives 1.67 MHz)")
    return parser


def runCounterCheck(args, programFile, loadArgs, picoBinary, parse, run, check, errors, passMessage):
    """Runs a script against the Pico and checks its counters: loads `programFile` with `loadArgs` (and args.clkDiv) when
    args.load, reads the counters (`parse`: a report line to counters), runs `run(link, before)` -> (problems, number
    checked), reads the counters again and adds `check(before, after)`. `errors`: the exceptions that end the run with
    their message. Prints FAIL with the problems, or `passMessage` (formatted with the number checked); returns the exit status."""
    from PioLink import Link
    log = ReportLog(args.pico, parse)
    try:
        if args.load:
            loadProgram(programFile, args.port, withClkDiv(loadArgs, args.clkDiv), baud=args.baud)
        before = log.latest(1.0)       # after the load: the pads switching on may have clocked the Pico
        if before is None:
            sys.exit(f"no report line from the Pico: is {picoBinary} running and the port right?")
        try:
            with Link.open(args.port, args.baud) as link:
                problems, checked = run(link, before)
        except errors as error:
            sys.exit(f"error: {error}")
        after = log.latest()
    finally:
        log.close()

    if after is None:
        problems.append("no report line from the Pico after the test")
    else:
        problems += check(before, after)
    if problems:
        if after is not None:
            print(f"counters before: {before}\ncounters after:  {after}")
        print("FAIL: " + "; ".join(problems))
        return 1
    print(passMessage.format(checked=checked))
    return 0
