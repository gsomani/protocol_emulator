#!/usr/bin/env python3
"""I2C master transactions through the FPGA's loaded I2c program (Pico/src/PioPrograms/I2c.pio).

  PioI2c.py write 50 10ABCD --port /dev/ttyUSB1       write bytes 10 AB CD to the device at 0x50
  PioI2c.py read 50 3 --port /dev/ttyUSB1             read 3 bytes
  PioI2c.py writeread 50 10 3 --port /dev/ttyUSB1     write the register number, repeated start, read 3
  PioI2c.py probe 50 --port /dev/ttyUSB1              does a device answer at 0x50?
  PioI2c.py roundtrip 50 --reg 20 --bytes 16 --port ...  write random bytes to a register file, read them back
  PioI2c.py write 50 10ABCD --dry-run Build/Frames/W  write the data frames W0.hex, W1.hex, ...
  PioI2c.py load --sdaPad 1 --clkDiv 42 --port ...    load I2c.pio with SDA on pad 1 and SCL on pad 2, about 20 kHz

Load the program first, with `load` above or with PioLoad.py (the settings, with the pad inversion, are loadArgs() here). The word encoding is in I2cTransaction.py. A NAK where one was not expected makes
the program raise IRQ 0 and stop; the host then sees no echo word for the byte and reports
"no acknowledge". Load the program again to recover (it releases both lines).
"""

import argparse
import sys
from pathlib import Path

from I2cTransaction import (
    I2cError,
    chunks,
    probeTransaction,
    readTransaction,
    roundTrip,
    run,
    runProbe,
    writeReadTransaction,
    writeTransaction,
)
from PicoSupport import loadProgram
from PioFrame import buildDataFrame, frameToHex
from PioLink import Link, LinkError


def loadArgs(sdaPad=0, clkDiv=2):
    """PioLoad.py arguments for I2c.pio with SDA on pad `sdaPad` and SCL on the next pad (the program wants SCL one pad
    above SDA; SDA is also the JMP pin, which reads the acknowledge, so it has to move with it). The pad outputs are open drain through an inverted output enable, so both pads start released
    (direction 1 and the pin value 0, see I2c.pio). One PIO cycle is clkDiv system clocks and a bit takes 32 of them:
    42 gives about 20 kHz at 27 MHz. The simulation testbench uses sdaPad 0 at clkDiv 2 (Makefile, i2cLoadArgs)."""
    mask = 3 << sdaPad
    return (f"--clkDiv {clkDiv} --inBase {sdaPad} --outBase {sdaPad} --outCount 1 --setBase {sdaPad} --setCount 1 "
            f"--sideBase {sdaPad + 1} --jmpPin {sdaPad} --inShift left --outShift left --autoPush 8 --autoPull 16 "
            f"--pinsDirInit {mask:#x} --oeInvert {mask:#x}")


def buildTransaction(args):
    if args.command == "write":
        return writeTransaction(args.address, bytes.fromhex(args.hexbytes), not args.nostop)
    if args.command == "read":
        return readTransaction(args.address, args.count, not args.nostop)
    if args.command == "writeread":
        return writeReadTransaction(args.address, bytes.fromhex(args.hexbytes), args.count)
    return probeTransaction(args.address)


def writeDryRun(transaction, prefix):
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    for i, chunk in enumerate(chunks(transaction.words)):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(buildDataFrame(chunk)))
        print(f"wrote {prefix}{i}.hex")


def hexInt(text):
    return int(text, 16)


def buildParser():
    parser = argparse.ArgumentParser(description="I2C transactions through the FPGA")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p, dryRun=True):
        p.add_argument("--port", help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=115200)
        if dryRun:
            p.add_argument("--dry-run", metavar="PREFIX", help="write the data frames PREFIX0.hex, ... and stop")
        p.add_argument("address", type=hexInt, help="7-bit device address in hex, e.g. 50")

    p = sub.add_parser("load", help="load I2c.pio into the FPGA with SDA and SCL on two adjacent pads")
    p.add_argument("--port", required=True, help="serial port, e.g. /dev/ttyUSB1")
    p.add_argument("--sdaPad", type=int, default=0, choices=range(0, 4), help="PIO pad of SDA; SCL is the next pad (default 0)")
    p.add_argument("--clkDiv", type=float, default=42, help="clock divider (default 42: about 20 kHz at 27 MHz)")

    p = sub.add_parser("write", help="write bytes")
    common(p)
    p.add_argument("hexbytes", help="bytes to write as hex")
    p.add_argument("--nostop", action="store_true", help="leave the bus busy (no stop condition)")
    p = sub.add_parser("read", help="read bytes")
    common(p)
    p.add_argument("count", type=int)
    p.add_argument("--nostop", action="store_true")
    p = sub.add_parser("writeread", help="write bytes, repeated start, read bytes")
    common(p)
    p.add_argument("hexbytes")
    p.add_argument("count", type=int)
    p = sub.add_parser("probe", help="does a device acknowledge this address?")
    common(p)
    p = sub.add_parser("roundtrip", help="write random bytes to a register file and read them back")
    common(p, dryRun=False)
    p.add_argument("--reg", type=hexInt, default=0x20, help="first register, hex (default 20)")
    p.add_argument("--bytes", type=int, default=16, dest="count")
    p.add_argument("--seed", type=int, default=1)
    return parser


def runRoundTrip(args):
    with Link.open(args.port, args.baud) as link:
        sent, received = roundTrip(link, args.address, args.reg, args.count, args.seed)
    if received == sent:
        print(f"PASS: {len(sent)} byte(s) written to register {args.reg:02x} of device {args.address:02x} "
              "and read back unchanged")
        return 0
    bad = [i for i in range(len(sent)) if received[i] != sent[i]]
    print(f"FAIL: {len(bad)} of {len(sent)} byte(s) differ, first at register {args.reg + bad[0]:02x}: "
          f"wrote {sent[bad[0]]:02x}, read {received[bad[0]]:02x}")
    return 1


def main():
    args = buildParser().parse_args()
    try:
        if args.command == "load":
            clkDiv = int(args.clkDiv) if args.clkDiv == int(args.clkDiv) else args.clkDiv
            loadProgram("I2c.pio", args.port, loadArgs(args.sdaPad, clkDiv))
            print(f"loaded I2c.pio: SDA pad {args.sdaPad}, SCL pad {args.sdaPad + 1}, clkDiv {clkDiv}")
            return 0
        if args.command == "roundtrip":
            if not args.port:
                sys.exit("give --port")
            return runRoundTrip(args)
        transaction = buildTransaction(args)
        if args.dry_run:
            writeDryRun(transaction, args.dry_run)
            return 0
        if not args.port:
            sys.exit("give --port to send, or --dry-run PREFIX")
        with Link.open(args.port, args.baud) as link:
            if args.command == "probe":
                found = runProbe(link, args.address)
                print(f"{args.address:02x}: {'ack' if found else 'no answer (reload the program to recover)'}")
                return 0 if found else 1
            data = run(link, transaction)
            if args.command in ("read", "writeread"):
                print(data.hex())
    except (LinkError, I2cError, ValueError) as error:
        sys.exit(f"error: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
