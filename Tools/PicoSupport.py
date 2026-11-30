"""What the Pico check scripts (SpiPicoCheck, Ps2PicoCheck, SwdPicoCheck, SwdCapture) have in common:
reading the Pico's USB serial port and loading a PIO program into the FPGA."""

import subprocess
import sys
from pathlib import Path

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


def loadProgram(programFile, port, loadArgs):
    """Loads Pico/src/PioPrograms/<programFile> into the FPGA with PioLoad.py; exits with its message on failure."""
    command = [sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAM_DIR / programFile), "--port", port] + loadArgs.split()
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        sys.exit(f"loading {programFile} failed: {result.stderr.strip() or result.stdout.strip()}")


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
