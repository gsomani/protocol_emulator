#!/usr/bin/env python3
"""SPI transfers through the FPGA's loaded SPI master program (SpiCpha0/SpiCpha1).

  PioSpi.py xfer A53CFF00 --port /dev/ttyUSB1          send these bytes, print the bytes read back
  PioSpi.py xfer A53CFF00 --dry-run Build/Frames/X.hex  write the data frame instead of sending
  PioSpi.py loopback --port /dev/ttyUSB1 --bytes 256    MOSI wired to MISO: every byte must come back

Load the program first with PioLoad.py. The programs shift 8-bit frames MSB
first with autopush/autopull at 8 bits: a byte is sent as a left-justified word
(byte << 24) and comes back in the low 8 bits of the word. Each transfer step
sends at most 8 bytes (the FIFO depth) and waits for the acknowledgement.
"""

import argparse
import random
import sys
from pathlib import Path

from PioFrame import MAX_DATA_WORDS, buildDataFrame, frameToHex
from PioLink import Link, LinkError


def toWords(data, justify):
    return [(b << 24) if justify == "left" else b for b in data]


def transfer(link, data, justify):
    """Sends `data` in FIFO-sized steps and returns the bytes read back."""
    received = []
    for start in range(0, len(data), MAX_DATA_WORDS):
        chunk = data[start:start + MAX_DATA_WORDS]
        link.send(buildDataFrame(toWords(chunk, justify)))
        link.expectOk("data frame")
        received += [w & 0xFF for w in link.readWords(len(chunk))]
    return bytes(received)


def runXfer(args):
    data = bytes.fromhex(args.hexbytes)
    if args.dry_run:
        Path(args.dry_run).parent.mkdir(parents=True, exist_ok=True)
        Path(args.dry_run).write_text(frameToHex(buildDataFrame(toWords(data, args.justify))))
        print(f"wrote {args.dry_run}")
        return 0
    link = Link.open(args.port, args.baud)
    try:
        print(transfer(link, data, args.justify).hex())
    finally:
        link.close()
    return 0


def runLoopback(args):
    link = Link.open(args.port, args.baud)
    rng = random.Random(args.seed)
    sent = bytes(rng.randrange(256) for _ in range(args.bytes))
    try:
        received = transfer(link, sent, args.justify)
    finally:
        link.close()
    if received == sent:
        print(f"PASS: {len(sent)} byte(s) came back unchanged through SPI")
        return 0
    bad = [i for i in range(len(sent)) if received[i] != sent[i]]
    print(f"FAIL: {len(bad)} of {len(sent)} byte(s) differ, first at index {bad[0]}: "
          f"sent {sent[bad[0]]:02x}, got {received[bad[0]]:02x}")
    return 1


def buildParser():
    parser = argparse.ArgumentParser(description="SPI transfers through the FPGA")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p):
        p.add_argument("--port", help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=115200)
        p.add_argument("--justify", choices=["left", "right"], default="left",
                       help="left: byte << 24 (programs that shift left); right: byte as is")
    xfer = sub.add_parser("xfer", help="send bytes, print what comes back")
    common(xfer)
    xfer.add_argument("hexbytes", help="bytes to send as hex, e.g. 9F000000")
    xfer.add_argument("--dry-run", metavar="FILE", help="write the data frame as hex text, do not send")
    xfer.set_defaults(handler=runXfer)
    loop = sub.add_parser("loopback", help="MOSI wired to MISO: send random bytes, expect them back")
    common(loop)
    loop.add_argument("--bytes", type=int, default=64)
    loop.add_argument("--seed", type=int, default=1)
    loop.set_defaults(handler=runLoopback)
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "xfer" and not args.port and not args.dry_run:
        sys.exit("give --port to send, or --dry-run FILE")
    if args.command == "loopback" and not args.port:
        sys.exit("give --port")
    try:
        return args.handler(args)
    except (LinkError, ValueError) as error:
        sys.exit(f"error: {error}")


if __name__ == "__main__":
    sys.exit(main())
