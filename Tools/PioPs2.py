#!/usr/bin/env python3
"""PS/2 host through the FPGA's loaded Ps2 program (Pico/src/PioPrograms/Ps2.pio).

  PioPs2.py send FF --port /dev/ttyUSB1 --expect 2    send a byte to the device, then read 2 reply bytes
  PioPs2.py send 55 --bad-parity --port ...            send with a wrong parity bit (the device answers FE)
  PioPs2.py recv 8 --port /dev/ttyUSB1                 read 8 bytes the device sends on its own
  PioPs2.py send ED --dry-run Build/Frames/Ps2Tx_ED.hex   write the data frame instead of sending

Load the program first with PioLoad.py (the settings are in Ps2.pio and LOAD_ARGS
below). Every device frame arrives as one word with the 11 bits in bits 31:21; a byte
sent to the device goes out as a word with the data, the odd parity bit and a stop
bit, and the program pushes 0xFFFFFFFF when the device has acknowledged it.
"""

import argparse
import sys
from dataclasses import dataclass
from pathlib import Path

from PioFrame import CLOCK_HZ, LINK_BAUD, buildDataFrame, frameToHex
from PioLink import Link, LinkError

SEND_DONE = 0xFFFFFFFF
FRAME_SHIFT = 21            # an 11-bit frame sits in bits 31:21 of its word

# PioLoad.py arguments for Ps2.pio (1 us per PIO cycle: the divider is the clock in MHz, 27 on the FPGA, 30 on the ASIC)
LOAD_ARGS = (f"--clkDiv {CLOCK_HZ // 1_000_000} --inBase 1 --outBase 1 --outCount 1 --setBase 0 --setCount 2 "
             "--jmpPin 0 --inShift right --outShift right --pinsDirInit 0x3 --oeInvert 0x3")


class Ps2Error(Exception):
    pass


def oddParityBit(byte):
    """The bit that makes the number of ones in byte + bit odd."""
    return 0 if (byte & 0xFF).bit_count() % 2 else 1


def txWord(byte, badParity=False):
    """The word that makes the program send `byte` (data, parity, stop bit)."""
    parity = oddParityBit(byte) ^ (1 if badParity else 0)
    return (byte & 0xFF) | (parity << 8) | (1 << 9)


@dataclass
class Frame:
    byte: int
    startOk: bool
    parityOk: bool
    stopOk: bool

    @property
    def ok(self):
        return self.startOk and self.parityOk and self.stopOk


def decodeFrame(word):
    """Splits a received word into the data byte and the three framing checks."""
    bits = (word >> FRAME_SHIFT) & 0x7FF
    byte = (bits >> 1) & 0xFF
    parityBit = (bits >> 9) & 1
    return Frame(byte=byte, startOk=(bits & 1) == 0,
                 parityOk=parityBit == oddParityBit(byte), stopOk=(bits >> 10) == 1)


def checkFrame(frame):
    if not frame.startOk:
        raise Ps2Error(f"bad start bit in a frame carrying {frame.byte:02x}")
    if not frame.parityOk:
        raise Ps2Error(f"parity error in {frame.byte:02x}")
    if not frame.stopOk:
        raise Ps2Error(f"bad stop bit in {frame.byte:02x}")


def sendByte(link, byte, badParity=False, timeout=2.0):
    """Sends `byte` and waits until the device has acknowledged it.

    Returns the frames that arrived before the acknowledgement (normally none)."""
    link.send(buildDataFrame([txWord(byte, badParity)]))
    link.expectOk("PS/2 byte")
    early = []
    while True:
        word = link.readWords(1, timeout)[0]
        if word == SEND_DONE:
            return early
        early.append(decodeFrame(word))


def receiveFrames(link, count, timeout=2.0):
    """Reads `count` frames the device sends and returns them decoded."""
    frames = []
    for word in link.readWords(count, timeout):
        if word == SEND_DONE:
            raise Ps2Error("got the send-done marker while waiting for device bytes")
        frames.append(decodeFrame(word))
    return frames


def receiveBytes(link, count, timeout=2.0):
    """Like receiveFrames but checks every frame and returns the bytes."""
    frames = receiveFrames(link, count, timeout)
    for frame in frames:
        checkFrame(frame)
    return bytes(f.byte for f in frames)


def hexByte(text):
    value = int(text, 16)
    if not 0 <= value <= 0xFF:
        raise argparse.ArgumentTypeError("a byte in hex, 00 to FF")
    return value


def buildParser():
    parser = argparse.ArgumentParser(description="PS/2 host through the FPGA")
    sub = parser.add_subparsers(dest="command", required=True)
    send = sub.add_parser("send", help="send a byte to the device")
    send.add_argument("byte", type=hexByte, help="the byte in hex, e.g. FF")
    send.add_argument("--bad-parity", action="store_true", help="send a wrong parity bit")
    send.add_argument("--expect", type=int, default=0, help="read this many reply bytes afterwards")
    send.add_argument("--dry-run", metavar="FILE", help="write the data frame as hex text, do not send")
    recv = sub.add_parser("recv", help="read bytes the device sends")
    recv.add_argument("count", type=int)
    for p in (send, recv):
        p.add_argument("--port", help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=LINK_BAUD)
        p.add_argument("--timeout", type=float, default=2.0, help="seconds to wait for each reply word")
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "send" and args.dry_run:
        Path(args.dry_run).parent.mkdir(parents=True, exist_ok=True)
        Path(args.dry_run).write_text(frameToHex(buildDataFrame([txWord(args.byte, args.bad_parity)])))
        print(f"wrote {args.dry_run}")
        return 0
    if not args.port:
        sys.exit("give --port")
    try:
        with Link.open(args.port, args.baud) as link:
            if args.command == "send":
                early = sendByte(link, args.byte, args.bad_parity, args.timeout)
                print(f"sent {args.byte:02x}, acknowledged" + (f", early frames: {[hex(f.byte) for f in early]}" if early else ""))
                if args.expect:
                    print(receiveBytes(link, args.expect, args.timeout).hex())
            else:
                print(receiveBytes(link, args.count, args.timeout).hex())
    except (LinkError, Ps2Error) as error:
        sys.exit(f"error: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
