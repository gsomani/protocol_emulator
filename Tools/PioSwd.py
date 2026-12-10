#!/usr/bin/env python3
"""SWD (Serial Wire Debug) master through the FPGA's loaded Swd program (Pico/src/PioPrograms/Swd.pio).

  PioSwd.py dpidr --port /dev/ttyUSB1 --targetsel 0x01002927     connect and read the DP's IDCODE
  PioSwd.py read dp 4 --port ...                                 read a DP register (address 0, 4, 8 or C)
  PioSwd.py write dp 8 00000000 --port ...                       write a DP register
  PioSwd.py script --dry-run Build/Frames/Swd_                   write the frames of the simulation script

Load the program first with PioLoad.py (the settings are LOAD_ARGS below). The program is a bit
shifter with two primitives, WRITE n bits and READ n bits (see Swd.pio); everything else, the
line reset, the request packet, the turnaround, the acknowledge, the data and its parity, is built
here, so a transaction is two exchanges with the FPGA: the request and the acknowledge first, then
the data once the target has said OK. The bits go out and come in least significant bit first.

A multidrop target (the RP2040 is) ignores everything after a line reset until it sees a TARGETSEL
write with its own ID: --targetsel gives it (RP2040 core 0: 0x01002927). The RP2350 is a single
debug port and needs no TARGETSEL (docs/Site/HardwareTests.md#hwT8).
"""

import argparse
import sys
from dataclasses import dataclass
from pathlib import Path

from PioFrame import DEFAULT_DATA_WORDS, buildDataFrame, writeFrames
from PioLink import Link, LinkError, sendWithResend
from PioLoad import intArg

# PioLoad.py arguments for Swd.pio: SWCLK is pad 0 (side-set), SWDIO pad 1; 1.5 MHz SWCLK
LOAD_ARGS = ("--clkDiv 2 --inBase 1 --outBase 1 --outCount 1 --setBase 1 --setCount 1 --sideBase 0 "
             "--inShift right --outShift right --pinsOutInit 0x1 --pinsDirInit 0x1")


ACK_OK, ACK_WAIT, ACK_FAULT = 1, 2, 4
ACK_NAMES = {ACK_OK: "OK", ACK_WAIT: "WAIT", ACK_FAULT: "FAULT"}

# DP register addresses (bits A[3:2] of the request are address >> 2)
DP_DPIDR, DP_ABORT = 0x0, 0x0           # read / write
DP_CTRLSTAT, DP_SELECT, DP_RDBUFF, DP_TARGETSEL = 0x4, 0x8, 0xC, 0xC
# the ADIv5 debug port, the same behind SWD and JTAG (SwdPicoCheck, JtagDueCheck)
CTRLSTAT_POWERUP = 0x50000000            # CSYSPWRUPREQ | CDBGPWRUPREQ
CDBGPWRUPACK, CSYSPWRUPACK = 1 << 29, 1 << 31
ABORT_CLEAR_ERRORS = 0x0000001E          # STKCMPCLR | STKERRCLR | WDERRCLR | ORUNERRCLR
ARM_DESIGNER = 0x23B                     # the JEDEC code of ARM in an IDCODE or DPIDR

JTAG_TO_SWD = 0xE79E                     # 16 bits, sent LSB first
ALERT_BYTES = bytes([0x92, 0xF3, 0x09, 0x62, 0x95, 0x2D, 0x85, 0x86,
                     0xE9, 0xAF, 0xDD, 0xE3, 0xA2, 0x0E, 0xBC, 0x19])   # selection alert, 128 bits
SWD_ACTIVATION = 0x1A                    # after 4 idle cycles: wakes SWD from the dormant state


class SwdError(Exception):
    pass


def checkPowerUp(ctrlStat):
    """Problems with the CTRL/STAT read after the power-up request."""
    problems = []
    if not ctrlStat & CDBGPWRUPACK:
        problems.append("CDBGPWRUPACK did not come up")
    if not ctrlStat & CSYSPWRUPACK:
        problems.append("CSYSPWRUPACK did not come up")
    return problems


@dataclass(frozen=True)
class Prim:
    """One shifter primitive: write `bits` bits of `value`, or read `bits` bits."""
    write: bool
    bits: int
    value: int = 0


def writeBits(bits, value):
    if not 1 <= bits <= 32:
        raise ValueError("1 to 32 bits per primitive")
    return Prim(True, bits, value & ((1 << bits) - 1))


def readBits(bits):
    if not 1 <= bits <= 32:
        raise ValueError("1 to 32 bits per primitive")
    return Prim(False, bits)


def primWords(prim):
    """The TX words of a primitive: the command word, then the data word for a write."""
    command = (prim.bits - 1) | (0x20 if prim.write else 0)
    return [command, prim.value] if prim.write else [command]


def parity(value):
    """Even parity: 1 if the number of ones is odd (the parity bit makes the total even)."""
    return value.bit_count() & 1


def packet(ap, read, address):
    """The 8 request bits, LSB first: start, APnDP, RnW, A[2], A[3], parity, stop, park."""
    a2, a3 = (address >> 2) & 1, (address >> 3) & 1
    bits = [1, int(ap), int(read), a2, a3]
    bits += [parity(sum(b << i for i, b in enumerate(bits[1:5])))]     # parity of APnDP, RnW, A2, A3
    bits += [0, 1]
    return sum(b << i for i, b in enumerate(bits))


def idle(cycles=8):
    return [writeBits(cycles, 0)]


def clocks(count):
    """`count` idle clocks (SWDIO low), for example to flush the last words out of a logic analyzer."""
    prims = []
    while count > 0:
        prims.append(writeBits(min(count, 32), 0))
        count -= 32
    return prims


def lineReset(idleClocks=True):
    """At least 50 clocks with SWDIO high, then (unless idleClocks is False) idle clocks with it low."""
    return [writeBits(32, 0xFFFFFFFF), writeBits(32, 0xFFFFFFFF)] + (idle() if idleClocks else [])


def jtagToSwd():
    """The JTAG-to-SWD select sequence: at least 50 clocks high, 0xE79E, at least 50 clocks high, idle clocks.

    The ones and 0xE79E must follow each other directly: a Cortex-M debug port that starts in JTAG mode
    reads SWDIO as TMS, the ones put its TAP in Test-Logic-Reset, and the pattern has to arrive from there
    (idle zeros in between would move the TAP to Run-Test/Idle and the switch would not happen)."""
    return lineReset(idleClocks=False) + [writeBits(16, JTAG_TO_SWD)] + lineReset()


def dormantToSwd():
    """Wakes a target from the dormant state: selection alert and the SWD activation code, then a line reset."""
    prims = [writeBits(8, 0xFF)]
    for i in range(0, 16, 4):
        prims.append(writeBits(32, int.from_bytes(ALERT_BYTES[i:i + 4], "little")))
    prims.append(writeBits(12, SWD_ACTIVATION << 4))        # 4 idle cycles, then the 8-bit code
    return prims + lineReset()


def targetSel(value):
    """A TARGETSEL write: the target does not acknowledge, the data goes out after the usual turnaround."""
    return ([writeBits(8, packet(False, False, DP_TARGETSEL)), readBits(4), readBits(1),
             writeBits(32, value), writeBits(1, parity(value))] + idle())


def requestPhase(ap, read, address):
    """The request and the acknowledge: one RX word holds the turnaround bit and the 3 ACK bits."""
    return [writeBits(8, packet(ap, read, address)), readBits(4)]


def ackFromWord(word):
    """The 3-bit acknowledge (OK 1, WAIT 2, FAULT 4) from the READ(4) word: bit 0 is the turnaround."""
    return (word >> 29) & 7


def readDataPhase():
    """After OK on a read: 32 data bits, the parity bit and the turnaround, then idle clocks."""
    return [readBits(32), readBits(2)] + idle()


def writeDataPhase(value):
    """After OK on a write: the turnaround, then 32 data bits and the parity bit, then idle clocks."""
    return [readBits(1), writeBits(32, value), writeBits(1, parity(value))] + idle()


def abortPhase():
    """After WAIT or FAULT: the turnaround, then idle clocks."""
    return [readBits(1)] + idle()


def groups(prims, maxWords=DEFAULT_DATA_WORDS):
    """Splits primitives into runs that each fit one data frame (a primitive is never split)."""
    result, current, count = [], [], 0
    for prim in prims:
        size = len(primWords(prim))
        if current and count + size > maxWords:
            result.append(current)
            current, count = [], 0
        current.append(prim)
        count += size
    if current:
        result.append(current)
    return result


def rxCount(prims):
    return sum(1 for p in prims if not p.write)


def exchange(link, prims, timeout=2.0):
    """Runs primitives; returns the RX words of the reads, in order.

    The primitives go out in frame-sized groups and each group's results are read before the
    next group is sent, so the RX FIFO cannot fill up and stop the program."""
    words = []
    for group in groups(prims):
        frame = buildDataFrame([w for p in group for w in primWords(p)])
        sendWithResend(link, frame, "SWD primitives")
        words += link.readWords(rxCount(group), timeout)
    return words


def connect(link, targetselValue=None, dormant=False, timeout=2.0):
    """Line reset, JTAG-to-SWD, and TARGETSEL for a multidrop target."""
    prims = (dormantToSwd() if dormant else []) + jtagToSwd()
    if targetselValue is not None:
        prims += targetSel(targetselValue)
    exchange(link, prims, timeout)


def readRegister(link, ap, address, retries=8, timeout=2.0):
    """One DP or AP register read; returns the 32-bit value (WAIT is retried)."""
    for _ in range(retries):
        ack = ackFromWord(exchange(link, requestPhase(ap, True, address), timeout)[0])
        if ack == ACK_OK:
            data, tail = exchange(link, readDataPhase(), timeout)
            if (tail >> 30) & 1 != parity(data):
                raise SwdError(f"parity error in the data {data:08x}")
            return data
        exchange(link, abortPhase(), timeout)
        if ack != ACK_WAIT:
            raise SwdError(f"read of {'AP' if ap else 'DP'} {address:x}: {ACK_NAMES.get(ack, f'no acknowledge ({ack:03b})')}")
    raise SwdError("the target kept answering WAIT")


def writeRegister(link, ap, address, value, retries=8, timeout=2.0):
    """One DP or AP register write (WAIT is retried)."""
    for _ in range(retries):
        ack = ackFromWord(exchange(link, requestPhase(ap, False, address), timeout)[0])
        if ack == ACK_OK:
            exchange(link, writeDataPhase(value), timeout)
            return
        exchange(link, abortPhase(), timeout)
        if ack != ACK_WAIT:
            raise SwdError(f"write of {'AP' if ap else 'DP'} {address:x}: {ACK_NAMES.get(ack, f'no acknowledge ({ack:03b})')}")
    raise SwdError("the target kept answering WAIT")


def scriptPhases(targetselValue):
    """The simulation script, as a list of primitive lists in the order they run.

    The target model answers WAIT to the first register request, so the DPIDR read is retried;
    then a CTRL/STAT write and read-back and a SELECT write. Every phase assumes the answer the
    model gives (the testbench cannot branch), so this is not a general-purpose sequence."""
    return [
        jtagToSwd() + targetSel(targetselValue),
        requestPhase(False, True, DP_DPIDR),                 # WAIT
        abortPhase(),
        requestPhase(False, True, DP_DPIDR),                 # OK
        readDataPhase(),
        requestPhase(False, False, DP_CTRLSTAT),
        writeDataPhase(0x50000000),
        requestPhase(False, True, DP_CTRLSTAT),
        readDataPhase(),
        requestPhase(False, False, DP_SELECT),
        writeDataPhase(0x00000010),
    ]


def writeScript(prefix, targetselValue):
    """Writes the data frames of the script as <prefix>0.hex, <prefix>1.hex, ... and <prefix>rx.txt
    (the number of RX words to read after each frame). Returns the number of frames."""
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    frames, rx = [], []
    for phase in scriptPhases(targetselValue):
        for group in groups(phase):
            frames.append(buildDataFrame([w for p in group for w in primWords(p)]))
            rx.append(rxCount(group))
    writeFrames(prefix, frames)
    Path(f"{prefix}rx.txt").write_text("".join(f"{n}\n" for n in rx))
    return len(frames)


def buildParser():
    parser = argparse.ArgumentParser(description="SWD master through the FPGA")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p):
        p.add_argument("--port", help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=115200)
        p.add_argument("--targetsel", type=intArg, default=None, help="TARGETSEL value for a multidrop target")
        p.add_argument("--dormant", action="store_true", help="send the dormant-to-SWD wake-up first")
        p.add_argument("--no-connect", action="store_true", help="skip the line reset sequence (already connected)")

    common(sub.add_parser("dpidr", help="connect and read the DP's IDCODE"))
    p = sub.add_parser("read", help="read a register")
    common(p)
    p.add_argument("space", choices=["dp", "ap"])
    p.add_argument("address", type=intArg)
    p = sub.add_parser("write", help="write a register")
    common(p)
    p.add_argument("space", choices=["dp", "ap"])
    p.add_argument("address", type=intArg)
    p.add_argument("value", type=lambda t: int(t, 16), help="value in hex")
    p = sub.add_parser("clocks", help="send idle clocks (SWDIO low)")
    common(p)
    p.add_argument("count", type=int)
    p = sub.add_parser("script", help="write the simulation frames")
    p.add_argument("--dry-run", required=True, metavar="PREFIX")
    p.add_argument("--targetsel", type=intArg, default=0x01002927)
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "script":
        print(f"wrote {writeScript(args.dry_run, args.targetsel)} frame(s) to {args.dry_run}*.hex and {args.dry_run}rx.txt")
        return 0
    if not args.port:
        sys.exit("give --port")
    try:
        with Link.open(args.port, args.baud) as link:
            if args.command == "clocks":
                exchange(link, clocks(args.count))
                return 0
            if not args.no_connect:
                connect(link, args.targetsel, args.dormant)
            if args.command == "dpidr":
                print(f"DPIDR {readRegister(link, False, DP_DPIDR):08x}")
            elif args.command == "read":
                print(f"{readRegister(link, args.space == 'ap', args.address):08x}")
            else:
                writeRegister(link, args.space == "ap", args.address, args.value)
    except (LinkError, SwdError) as error:
        sys.exit(f"error: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
