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
