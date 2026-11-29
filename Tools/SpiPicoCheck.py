#!/usr/bin/env python3
"""SPI test against the Pico as an SPI slave (Pico/src/bin/SpiSlaveCounter.rs).

  SpiPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --bytes 64

The FPGA runs SpiCpha1 (load it first, see docs/FpgaPioDesign.md 10.11). The Pico returns a
counter on MISO (00 80 81 82 ... in every burst, restarting after every idle gap; the leading 00
is its empty shift register) and reports what it received on MOSI over its USB serial port.
Two checks, one per direction:
  MISO: each chunk of 8 bytes the FPGA reads is 00 80 81 82 83 84 85 86
  MOSI: the Pico's count rose by exactly the bytes sent and its last 16 received bytes
        equal the last 16 sent
"""

import argparse
import random
import re
import sys
import time

from PioFrame import MAX_DATA_WORDS
from PioLink import Link, LinkError
from PioSpi import transfer

LINE = re.compile(r"SpiSlaveCounter: rx=(\d+) last=([0-9a-f]{32}) tx=([0-9a-f]{2})")
WINDOW = 16
FIRST_TX_BYTE = 0x80


def parsePicoLine(text):
    """(bytes received, last 16 bytes oldest first, next tx byte) from a report line, or None."""
    found = LINE.search(text)
    if not found:
        return None
    return int(found.group(1)), bytes.fromhex(found.group(2)), int(found.group(3), 16)


def expectedMiso(position):
    """The byte the Pico shifts out at `position` within a chunk: 00, then 80 81 82 ...

    The PL022 slave starts every burst (after an idle reset) with its empty shift register,
    because without a chip select edge it never sees a frame start and takes the first FIFO
    byte only for the second word; the counter follows."""
    return 0x00 if position == 0 else FIRST_TX_BYTE + position - 1


def firstCounterBreak(miso, chunk=MAX_DATA_WORDS):
    """Index of the first byte that is not what expectedMiso gives for its place, or None.

    The Pico restarts at the start of every burst, and the host sends the bytes in
    chunks of `chunk` with a gap between them."""
    for i, value in enumerate(miso):
        if value != expectedMiso(i % chunk):
            return i
    return None


def checkMosi(sent, countBefore, countAfter, last):
    """Problems found in what the Pico says it received (empty list = fine)."""
    problems = []
    if countAfter - countBefore != len(sent):
        problems.append(f"the Pico counted {countAfter - countBefore} byte(s), {len(sent)} were sent")
    tail = sent[-WINDOW:]
    if last[WINDOW - len(tail):] != tail:
        problems.append(f"the Pico's last bytes {last.hex()} do not end with the bytes sent {tail.hex()}")
    return problems


class PicoLog:
    """Reads the Pico's report lines from its USB serial port."""

    def __init__(self, portName):
        import serial
        self.port = serial.serial_for_url(portName, baudrate=115200, timeout=0.2)
        self.text = ""

    def latest(self, atLeast=0, timeout=3.0):
        """The newest report with at least `atLeast` bytes received, or None after `timeout`."""
        deadline = time.monotonic() + timeout
        best = None
        while time.monotonic() < deadline:
            self.text += self.port.read(512).decode(errors="replace")
            self.text = self.text[-2000:]
            for line in self.text.splitlines():
                parsed = parsePicoLine(line)
                if parsed and parsed[0] >= atLeast and (best is None or parsed[0] >= best[0]):
                    best = parsed
            if best is not None and best[0] >= atLeast:
                return best
        return best

    def close(self):
        self.port.close()


def main():
    parser = argparse.ArgumentParser(description="SPI test against the Pico as a slave")
    parser.add_argument("--port", required=True, help="FPGA serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--pico", required=True, help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--bytes", type=int, default=64)
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()

    log = PicoLog(args.pico)
    try:
        before = log.latest()
        if before is None:
            sys.exit("no report line from the Pico: is SpiSlaveCounter running and the port right?")
        rng = random.Random(args.seed)
        sent = bytes(rng.randrange(256) for _ in range(args.bytes))
        try:
            with Link.open(args.port, args.baud) as link:
                miso = transfer(link, sent, "left")
        except LinkError as error:
            sys.exit(f"error: {error}")
        after = log.latest(atLeast=before[0] + len(sent))
    finally:
        log.close()

    problems = []
    breakAt = firstCounterBreak(miso)
    if breakAt is not None:
        problems.append(f"MISO is not the 00, 80, 81, ... counter at byte {breakAt}: {miso[max(0, breakAt - 2):breakAt + 2].hex()}")
    if after is None:
        problems.append("no report line from the Pico after the transfer")
    else:
        problems += checkMosi(sent, before[0], after[0], after[1])
    if problems:
        print("FAIL: " + "; ".join(problems))
        print(f"MISO read: {miso.hex()}")
        return 1
    print(f"PASS: {len(sent)} byte(s) both ways: MISO counted 00 80 81 ... in every chunk, "
          f"and the Pico received exactly the bytes sent")
    return 0


if __name__ == "__main__":
    sys.exit(main())
