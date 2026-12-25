#!/usr/bin/env python3
"""Loads an assembled PIO program into the FPGA over the USB serial port.

  PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 \\
             --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \\
             --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
  PioLoad.py Build/SpiCpha0 --dry-run Build/Frames/SpiCpha0.hex ...

The program is a .pio file (assembled with Tools/PioToHex) or the prefix of an
already assembled Build/<Name> (.hex and .json). --dry-run writes the frame as
hex text, one byte per line, instead of sending it. When sending, the tool waits
for the FPGA's acknowledgement and reports its status; the FPGA starts the
program when the frame's checksum is good.
"""

import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

from PioFrame import LINK_BAUD, LoadConfig, buildFrame, frameToHex, loadMeta
from PioLink import Link, LinkError

ASSEMBLER = Path(__file__).resolve().parent / "PioToHex" / "target" / "release" / "PioToHex"


def assemble(pioFile, programName):
    """Runs PioToHex into a temporary directory and returns the loaded metadata."""
    with tempfile.TemporaryDirectory() as tmp:
        prefix = Path(tmp) / "Program"
        command = [str(ASSEMBLER), pioFile, str(prefix)] + ([programName] if programName else [])
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        if result.returncode != 0:
            sys.exit(f"assembler failed:\n{result.stderr.strip()}")
        return loadMeta(str(prefix))


def intArg(text):
    return int(text, 0)


def buildParser():
    parser = argparse.ArgumentParser(description="Load a PIO program into the FPGA over UART")
    parser.add_argument("program", help=".pio file, or prefix of an assembled Build/<Name>")
    parser.add_argument("--name", help="program name when the .pio file holds several")
    parser.add_argument("--port", help="serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--baud", type=int, default=LINK_BAUD)
    parser.add_argument("--dry-run", metavar="FILE", help="write the frame as hex text instead of sending")
    parser.add_argument("--clkDiv", type=float, default=1.0, help="clock divider, 1 .. 65535.996")
    for name in ("inBase", "outBase", "outCount", "setBase", "setCount", "sideBase", "jmpPin",
                 "statusSel", "statusN"):
        parser.add_argument("--" + name, type=intArg, default=0)
    parser.add_argument("--inShift", choices=["left", "right"], default="right")
    parser.add_argument("--outShift", choices=["left", "right"], default="right")
    parser.add_argument("--autoPush", type=int, default=0, help="threshold in bits; 0 = off")
    parser.add_argument("--autoPull", type=int, default=0, help="threshold in bits; 0 = off")
    parser.add_argument("--joinRx", action="store_true",
                        help="FJOIN_RX: the RX FIFO uses the TX FIFO's memory (64 words on the chip, not 16); no data can be sent to the engine")
    parser.add_argument("--pinsOutInit", type=intArg, default=0, help="initial pin levels")
    parser.add_argument("--oeInvert", type=intArg, default=0,
                        help="pads that drive when their direction bit is 0 (open drain, I2C); bit n = pad n")
    parser.add_argument("--engine", type=int, default=0, choices=[0, 1], help="which of the loader's two engines gets the program (they share the pads)")
    parser.add_argument("--pinsDirInit", type=intArg, default=0, help="initial pin directions (1 = output)")
    crc = parser.add_argument_group("CRC unit", "settings of the engine's CRC register (Tools/PioCrcModel.py); it acts when the program feeds it and switches it on")
    crc.add_argument("--crcWidth", type=int, default=32, help="1 .. 32 bits")
    crc.add_argument("--crcPoly", type=intArg, default=0, help="polynomial (reflected form with --crcReflected)")
    crc.add_argument("--crcInit", type=intArg, default=0)
    crc.add_argument("--crcXorOut", type=intArg, default=0, help="what `mov x, crc` reads is the register XOR this")
    crc.add_argument("--crcResidue", type=intArg, default=0, help="the register after good data and its CRC: the status `CRC good` (--statusSel 2)")
    crc.add_argument("--crcReflected", action="store_true", help="shift right (LSB-first CRCs such as USB and CRC-32)")
    crc.add_argument("--crcFeed", default="", choices=("", "in", "out", "in,out", "out,in"), help="which shifts feed the CRC: in, out, or in,out")
    return parser


def configFromArgs(args):
    return LoadConfig(
        clkDiv=args.clkDiv, inBase=args.inBase, outBase=args.outBase, outCount=args.outCount,
        setBase=args.setBase, setCount=args.setCount, sideBase=args.sideBase, jmpPin=args.jmpPin,
        inShiftRight=args.inShift == "right", outShiftRight=args.outShift == "right",
        autoPush=args.autoPush, autoPull=args.autoPull, joinRx=args.joinRx, statusSel=args.statusSel,
        statusN=args.statusN, pinsOutInit=args.pinsOutInit, pinsDirInit=args.pinsDirInit,
        padOeInvert=args.oeInvert, crcWidth=args.crcWidth, crcPoly=args.crcPoly, crcInit=args.crcInit, crcXorOut=args.crcXorOut,
        crcResidue=args.crcResidue, crcReflected=args.crcReflected, crcFeedIn="in" in args.crcFeed.split(","), crcFeedOut="out" in args.crcFeed.split(","))


def sendFrame(frame, portName, baud, engine=0):
    """Sends the frame and waits for the acknowledgement; exits on any failure."""
    try:
        with Link.open(portName, baud) as link:
            link.send(frame)
            link.expectOk("program load", engine=engine)
    except LinkError as error:
        sys.exit(f"error: {error}")


def main():
    args = buildParser().parse_args()
    if not args.port and not args.dry_run:
        sys.exit("give --port to send, or --dry-run FILE to write the frame")
    try:
        meta = (assemble(args.program, args.name) if args.program.endswith(".pio")
                else loadMeta(args.program))
        frame = buildFrame(meta, configFromArgs(args), args.engine)
    except (ValueError, OSError) as error:
        sys.exit(f"error: {error}")
    print(f"{len(meta.words)} instruction word(s), frame of {len(frame)} bytes "
          f"(about {len(frame) * 10 / args.baud * 1000:.1f} ms at {args.baud} baud)")
    if args.dry_run:
        Path(args.dry_run).parent.mkdir(parents=True, exist_ok=True)
        Path(args.dry_run).write_text(frameToHex(frame))
        print(f"wrote {args.dry_run}")
    else:
        sendFrame(frame, args.port, args.baud, args.engine)
        print("loaded: the FPGA accepted the program and started it")
    return 0


if __name__ == "__main__":
    sys.exit(main())
