#!/usr/bin/env python3
"""JTAG master through the FPGA's loaded Jtag program (Pico/src/PioPrograms/Jtag.pio).

  PioJtag.py idcode --port /dev/ttyUSB1                  reset the TAP and read its IDCODE
  PioJtag.py reset --port ...                            five TMS ones, then Run-Test/Idle
  PioJtag.py swd-to-jtag --port ...                      switch an ARM debug port from SWD back to JTAG
  PioJtag.py ir 2 4 --port ...                           scan 4 bits (value 2) into the instruction register
  PioJtag.py dr 0 32 --port ...                          scan 32 bits (value 0) through the data register
  PioJtag.py script --dry-run Build/Frames/Jtag_         write the frames of the simulation script

Load the program first with PioLoad.py (the settings are LOAD_ARGS below). The program is a bit
shifter with one primitive: n clocks (1 to 16), with a TDI and a TMS bit for each clock, and one RX
word with the TDO bit sampled at each clock (see Jtag.pio). The walk through the TAP state machine,
the instruction and data register scans, are built here. Values go in and out least significant
bit first, which is also the order the bits shift through the register.

Every function that builds clocks assumes the TAP is in Run-Test/Idle on entry and leaves it there.
"""

import argparse
import sys
import time
from dataclasses import dataclass
from pathlib import Path

from PioFrame import DEFAULT_DATA_WORDS, STATUS_NAMES, buildDataFrame, frameToHex
from PioLink import Link, LinkError

# PioLoad.py arguments for Jtag.pio: TCK is pad 0 (side-set), TDI and TMS pads 1 and 2 (OUT pins), TDO
# pad 3 (IN pin); 1.69 MHz TCK
LOAD_ARGS = ("--clkDiv 2 --inBase 3 --outBase 1 --outCount 2 --sideBase 0 "
             "--inShift right --outShift right --pinsOutInit 0x1 --pinsDirInit 0x7")

# frame statuses worth resending: 1 bad checksum, 4 timeout (the frame was damaged on the serial link and had
# no effect), 6 TX FIFO too full (the engine is still working through the last frame)
RESEND_STATUSES = {1, 4, 6}
RESEND_ATTEMPTS = 8

MAX_CLOCKS = 16                 # clocks per primitive: one 32-bit data word holds a TDI and a TMS bit for each


class JtagError(Exception):
    pass


@dataclass(frozen=True)
class Prim:
    """One shifter primitive: `bits` clocks; bit k of tdi and tms is what the target sees at clock k."""
    bits: int
    tdi: int
    tms: int


def primWords(prim):
    """The TX words of a primitive: the command word, then the TDI/TMS pairs (TDI at bit 2k, TMS at bit 2k + 1)."""
    pairs = 0
    for k in range(prim.bits):
        pairs |= ((prim.tdi >> k) & 1) << (2 * k)
        pairs |= ((prim.tms >> k) & 1) << (2 * k + 1)
    return [prim.bits - 1, pairs]


def toPrims(clocks):
    """Packs a list of (tdi, tms) clocks into primitives of at most MAX_CLOCKS clocks."""
    prims = []
    for start in range(0, len(clocks), MAX_CLOCKS):
        chunk = clocks[start:start + MAX_CLOCKS]
        prims.append(Prim(len(chunk),
                          sum((tdi & 1) << k for k, (tdi, _) in enumerate(chunk)),
                          sum((tms & 1) << k for k, (_, tms) in enumerate(chunk))))
    return prims


def sampleBits(words, prims):
    """The TDO samples of a run of primitives, one per clock in order, from their RX words."""
    samples = []
    for word, prim in zip(words, prims):
        value = (word >> (32 - prim.bits)) & ((1 << prim.bits) - 1)
        samples += [(value >> k) & 1 for k in range(prim.bits)]
    return samples


def bitsToInt(bits):
    return sum(b << i for i, b in enumerate(bits))


def groups(prims, maxWords=DEFAULT_DATA_WORDS):
    """Splits primitives into runs that each fit one data frame (a primitive is never split)."""
    per = maxWords // 2
    return [prims[i:i + per] for i in range(0, len(prims), per)]


def resetClocks():
    """Five clocks with TMS high (Test-Logic-Reset from any state), then one low to Run-Test/Idle."""
    return [(0, 1)] * 5 + [(0, 0)]


def idleClocks(count):
    return [(0, 0)] * count


SWD_TO_JTAG = 0xE73C            # 16 bits on SWDIO/TMS, LSB first: switches an ARM SWJ-DP from SWD to JTAG


def swdToJtagClocks():
    """The SWD-to-JTAG select sequence of an ARM SWJ-DP, then a reset to Run-Test/Idle: at least 50 clocks with
    TMS high, the 16 bits 0xE73C (LSB first) on TMS, and the five-ones reset. A DP that a previous SWD session
    switched to SWD stays there until this (or a power-on reset); a DP that is already in JTAG mode just sees
    TMS wiggle and the final reset puts its TAP back in Test-Logic-Reset."""
    return ([(0, 1)] * 51 + [(0, (SWD_TO_JTAG >> i) & 1) for i in range(16)] + resetClocks())


def scanClocks(value, length, instruction):
    """A scan from Run-Test/Idle back to Run-Test/Idle: select, capture, shift `length` bits with TMS high on
    the last, update, idle. Returns (clocks, index of the first shift clock): the TDO samples from that
    index on, `length` of them, are the captured register contents, the first one the register's bit 0."""
    if length < 1:
        raise ValueError("a scan shifts at least one bit")
    walk = [(0, 1)] + ([(0, 1)] if instruction else []) + [(0, 0), (0, 0)]
    data = [((value >> i) & 1, int(i == length - 1)) for i in range(length)]
    return walk + data + [(0, 1), (0, 0)], len(walk)


def rxCount(prims):
    return len(prims)


def exchange(link, prims, timeout=2.0):
    """Runs primitives; returns the TDO samples, one per clock.

    The primitives go out in frame-sized groups and each group's results are read before the
    next group is sent, so the RX FIFO cannot fill up and stop the program."""
    words = []
    for group in groups(prims):
        frame = buildDataFrame([w for p in group for w in primWords(p)])
        for attempt in range(RESEND_ATTEMPTS):
            link.send(frame)
            status = link.expectAck()
            if status == 0:
                break
            if status not in RESEND_STATUSES or attempt == RESEND_ATTEMPTS - 1:
                raise LinkError(f"JTAG primitives refused: {STATUS_NAMES.get(status, status)}")
            time.sleep(0.01)            # a damaged frame had no effect on the target: send it again
        words += link.readWords(rxCount(group), timeout)
    return sampleBits(words, prims)


def reset(link, timeout=2.0):
    """Test-Logic-Reset, then Run-Test/Idle. The reset selects the IDCODE register in most TAPs."""
    exchange(link, toPrims(resetClocks()), timeout)


def swdToJtag(link, timeout=2.0):
    """Sends the SWD-to-JTAG sequence (see swdToJtagClocks); the TAP ends in Run-Test/Idle."""
    exchange(link, toPrims(swdToJtagClocks()), timeout)


def scan(link, value, length, instruction, timeout=2.0):
    """Shifts `length` bits of `value` through the instruction or data register; returns the bits that came out."""
    clocks, first = scanClocks(value, length, instruction)
    samples = exchange(link, toPrims(clocks), timeout)
    return bitsToInt(samples[first:first + length])


def readIdcode(link, timeout=2.0):
    """Resets the TAP and shifts out the 32-bit IDCODE register, which a reset selects."""
    reset(link, timeout)
    idcode = scan(link, 0, 32, False, timeout)
    if idcode & 1 == 0 or idcode == 0xFFFFFFFF:
        raise JtagError(f"no IDCODE: the register read {idcode:08x} (bit 0 of an IDCODE is 1; 00000000 or "
                        "FFFFFFFF usually means TDO is not connected)")
    return idcode


def scriptPhases():
    """The simulation script: a list of (clocks, scans) where each scan is (first clock in the phase,
    length, the value the TAP model must return). The expected values are written out in
    <prefix>scan.txt with the clock offset in the whole run, which the testbench compares with the
    TDO samples. The model starts in Test-Logic-Reset."""
    phases = []

    def phase(clocks, scans=()):
        phases.append((clocks, list(scans)))

    def scanPhase(value, length, instruction, expected):
        clocks, first = scanClocks(value, length, instruction)
        phase(clocks, [(first, length, expected)])

    phase(resetClocks())
    scanPhase(0, 32, False, 0x1BA00477)              # IDCODE, selected by the reset
    scanPhase(0x2, 4, True, 0x1)                     # USER; Capture-IR loads 0001
    scanPhase(0xCAFEF00D, 32, False, 0x00000000)     # USER captured 0
    scanPhase(0x12345678, 32, False, 0xCAFEF00D)     # USER captured the last value
    scanPhase(0xF, 4, True, 0x1)                     # BYPASS
    scanPhase(0xA5, 8, False, 0x4A)                  # one bit of delay through the bypass register
    phase(idleClocks(3) + resetClocks())             # reset selects IDCODE again
    scanPhase(0, 32, False, 0x1BA00477)
    return phases


def writeScript(prefix):
    """Writes the data frames of the script as <prefix>0.hex, <prefix>1.hex, ..., <prefix>rx.txt (the
    number of RX words to read after each frame), <prefix>prims.txt (the clocks of each primitive, which
    tells how many TDO samples each RX word holds) and <prefix>scan.txt (a line `<first clock> <length>
    <expected hex>` for each scan, the clock counted over the whole run). Returns the number of frames."""
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    frames, rx, primClocks, scanLines, offset = [], [], [], [], 0
    for clocks, scans in scriptPhases():
        primClocks += [p.bits for p in toPrims(clocks)]
        for group in groups(toPrims(clocks)):
            frames.append(buildDataFrame([w for p in group for w in primWords(p)]))
            rx.append(rxCount(group))
        scanLines += [f"{offset + first} {length} {expected:x}\n" for first, length, expected in scans]
        offset += len(clocks)
    for i, frame in enumerate(frames):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(frame))
    Path(f"{prefix}rx.txt").write_text("".join(f"{n}\n" for n in rx))
    Path(f"{prefix}prims.txt").write_text("".join(f"{n}\n" for n in primClocks))
    Path(f"{prefix}scan.txt").write_text("".join(scanLines))
    return len(frames)


def intArg(text):
    return int(text, 0)


def buildParser():
    parser = argparse.ArgumentParser(description="JTAG master through the FPGA")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p):
        p.add_argument("--port", help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=115200)

    common(sub.add_parser("idcode", help="reset the TAP and read its IDCODE"))
    common(sub.add_parser("reset", help="Test-Logic-Reset, then Run-Test/Idle"))
    common(sub.add_parser("swd-to-jtag", help="switch an ARM SWJ-DP from SWD to JTAG, then reset the TAP"))
    for name, text in (("ir", "scan the instruction register"), ("dr", "scan the data register")):
        p = sub.add_parser(name, help=text)
        common(p)
        p.add_argument("value", type=intArg, help="the bits to shift in (LSB first)")
        p.add_argument("length", type=int, help="how many bits")
    p = sub.add_parser("clocks", help="send idle clocks (Run-Test/Idle)")
    common(p)
    p.add_argument("count", type=int)
    p = sub.add_parser("script", help="write the simulation frames")
    p.add_argument("--dry-run", required=True, metavar="PREFIX")
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "script":
        print(f"wrote {writeScript(args.dry_run)} frame(s) to {args.dry_run}*.hex, {args.dry_run}rx.txt, {args.dry_run}prims.txt and {args.dry_run}scan.txt")
        return 0
    if not args.port:
        sys.exit("give --port")
    try:
        with Link.open(args.port, args.baud) as link:
            if args.command == "idcode":
                print(f"IDCODE {readIdcode(link):08x}")
            elif args.command == "reset":
                reset(link)
            elif args.command == "swd-to-jtag":
                swdToJtag(link)
            elif args.command == "clocks":
                exchange(link, toPrims(idleClocks(args.count)))
            else:
                print(f"{scan(link, args.value, args.length, args.command == 'ir'):x}")
    except (LinkError, JtagError, ValueError) as error:
        sys.exit(f"error: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
