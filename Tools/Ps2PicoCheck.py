#!/usr/bin/env python3
"""PS/2 test against the Pico as a PS/2 keyboard (Pico/src/bin/Ps2Device.rs).

  Ps2PicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load

The FPGA runs Ps2.pio (--load loads it first; see docs/FpgaPioDesign.md 10.12). The test
sends the commands below to the Pico and checks every reply byte (and its parity and stop
bits) that comes back, then checks from the Pico's own report line that it received exactly
the bytes sent, with the one wrong parity bit counted and one clock inhibit per byte.
"""

import argparse
import re
import subprocess
import sys
import time
from pathlib import Path

from PioLink import Link, LinkError
from PioPs2 import LOAD_ARGS, Ps2Error, receiveBytes, sendByte

LINE = re.compile(r"Ps2Device: rx=(\d+) last=([0-9a-f]{32}) parityErrors=(\d+) sent=(\d+) inhibits=(\d+)")
WINDOW = 16
SCAN_CODES = bytes([0x1C, 0xF0, 0x1C, 0xE0, 0x75, 0xE0, 0xF0, 0x75])
TOOLS = Path(__file__).resolve().parent
PROGRAM = TOOLS.parent / "Pico" / "src" / "PioPrograms" / "Ps2.pio"

# (byte, wrong parity?) in the order they are sent
SEQUENCE = [(0xFF, False), (0xED, False), (0x02, False), (0xEE, False), (0xF2, False),
            (0xF4, False), (0x55, True), (0x10, False), (0xA7, False)]


def parsePicoLine(text):
    """(received, last 16 bytes, parity errors, sent, inhibits) from a report line, or None."""
    found = LINE.search(text)
    if not found:
        return None
    return (int(found.group(1)), bytes.fromhex(found.group(2)), int(found.group(3)),
            int(found.group(4)), int(found.group(5)))


def expectedReplies(sequence):
    """The reply bytes the keyboard sends for each command, as a list of byte strings."""
    replies, ledNext = [], False
    for byte, badParity in sequence:
        if badParity:
            replies.append(b"\xFE")
        elif ledNext:
            ledNext = False
            replies.append(b"\xFA")
        elif byte == 0xFF:
            replies.append(b"\xFA\xAA")
        elif byte == 0xED:
            replies.append(b"\xFA")
            ledNext = True
        elif byte == 0xEE:
            replies.append(b"\xEE")
        elif byte == 0xF2:
            replies.append(b"\xFA\xAB\x83")
        elif byte == 0xF4:
            replies.append(b"\xFA" + SCAN_CODES)
        else:
            replies.append(b"\xFA")
    return replies


def checkPico(sequence, before, after):
    """Problems found by comparing the Pico's counters before and after the run."""
    problems = []
    sentBytes = bytes(byte for byte, _ in sequence)
    badCount = sum(1 for _, bad in sequence if bad)
    replyBytes = sum(len(r) for r in expectedReplies(sequence))
    if after[0] - before[0] != len(sentBytes):
        problems.append(f"the Pico received {after[0] - before[0]} byte(s), {len(sentBytes)} were sent")
    tail = sentBytes[-WINDOW:]
    if after[1][WINDOW - len(tail):] != tail:
        problems.append(f"the Pico's last bytes {after[1].hex()} do not end with {tail.hex()}")
    if after[2] - before[2] != badCount:
        problems.append(f"the Pico counted {after[2] - before[2]} parity error(s), {badCount} were sent")
    if after[3] - before[3] != replyBytes:
        problems.append(f"the Pico sent {after[3] - before[3]} byte(s), {replyBytes} were expected")
    if after[4] - before[4] != len(sentBytes):
        problems.append(f"the Pico saw {after[4] - before[4]} clock inhibit(s), {len(sentBytes)} were sent")
    return problems


class PicoLog:
    """Reads the Pico's report lines from its USB serial port."""

    def __init__(self, portName):
        import serial
        self.port = serial.serial_for_url(portName, baudrate=115200, timeout=0.2)
        self.text = ""

    def latest(self, settleSeconds=0.6):
        """The newest report line after waiting `settleSeconds` for the Pico to print one."""
        deadline = time.monotonic() + settleSeconds
        while time.monotonic() < deadline:
            self.text += self.port.read(512).decode(errors="replace")
        self.text = self.text[-2000:]
        best = None
        for line in self.text.splitlines():
            parsed = parsePicoLine(line)
            if parsed:
                best = parsed
        return best

    def close(self):
        self.port.close()


def loadProgram(port):
    command = [sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAM), "--port", port] + LOAD_ARGS.split()
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        sys.exit(f"loading Ps2.pio failed: {result.stderr.strip() or result.stdout.strip()}")


def main():
    parser = argparse.ArgumentParser(description="PS/2 test against the Pico as a keyboard")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--load", action="store_true", help="load Ps2.pio into the FPGA first")
    args = parser.parse_args()

    log = PicoLog(args.pico)
    try:
        if args.load:
            loadProgram(args.port)      # first: a program that was driving the lines before this one
                                        # ends a clock inhibit the Pico was still waiting out
        before = log.latest(1.0)
        if before is None:
            sys.exit("no report line from the Pico: is Ps2Device running and the port right?")
        expected = expectedReplies(SEQUENCE)
        problems = []
        try:
            with Link.open(args.port, args.baud) as link:
                for (byte, bad), want in zip(SEQUENCE, expected, strict=True):
                    sendByte(link, byte, bad)
                    got = receiveBytes(link, len(want))
                    flag = " (wrong parity)" if bad else ""
                    print(f"sent {byte:02x}{flag}: got {got.hex()} (expected {want.hex()})")
                    if got != want:
                        problems.append(f"after {byte:02x} the Pico answered {got.hex()}, expected {want.hex()}")
        except (LinkError, Ps2Error) as error:
            sys.exit(f"error: {error}")
        after = log.latest()
    finally:
        log.close()

    if after is None:
        problems.append("no report line from the Pico after the test")
    else:
        problems += checkPico(SEQUENCE, before, after)
    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print(f"PASS: {len(SEQUENCE)} command(s) sent, every reply correct, and the Pico saw exactly those bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
