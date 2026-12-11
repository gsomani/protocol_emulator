#!/usr/bin/env python3
"""10BASE-T frames through the FPGA's PHY (Fpga/Ethernet) and the transmit MAC on engine 0 (Fpga/Ethernet/EthMacTX.pio).

  PioEthernet.py load --port /dev/ttyUSB1                       load EthMacTX on engine 0
  PioEthernet.py send 48656c6c6f --port /dev/ttyUSB1            send one frame with this payload (hex; padded to 46 bytes)
  PioEthernet.py send 48656c6c6f --dst 001122334455 --type 0800 --port /dev/ttyUSB1
  PioEthernet.py send --raw ffffffffffff02...  --port ...       send these frame bytes as they are (the FCS is added)
  PioEthernet.py script --dry-run Build/Frames/Eth_             write the frames of the simulation (PioLoadTopEthernetTb)

A frame on the line is the preamble (55 x 7), the SFD (D5), the frame (destination, source, EtherType, payload of at
least 46 bytes) and its FCS: the CRC-32 of the frame, least significant byte first. The MAC sends every byte low
nibble first. What the engine gets is a header word (the number of nibbles - 1) and then the line bytes, four to a
word, little endian (macWords).

The host link is about a hundred times slower than the line, so the MAC waits until the whole frame is in its TX FIFO
(512 words: frames up to MAX_FRAME_BYTES): the tool pushes the words in data frames of up to 64, then sets IRQ flag 0
with a host-link IRQ frame (goFrame), which starts the MAC. Engine 1 stays free (for the receiver).
"""

import argparse
import subprocess
import sys
import zlib
from pathlib import Path

from PioFrame import MAX_DATA_WORDS, buildDataFrame, buildIrqFrame, frameToHex
from PioLink import Link, LinkError, sendWithResend

TOOLS = Path(__file__).resolve().parent
PROGRAM_DIR = TOOLS.parent / "Fpga" / "Ethernet"

PREAMBLE = bytes([0x55] * 7)
SFD = 0xD5
FCS_RESIDUE = 0x2144DF1C            # zlib.crc32 of a frame followed by its good FCS
MIN_PAYLOAD = 46                    # a shorter payload is padded with zeros (a frame of 64 bytes with its FCS)
HEADER_BYTES = 14                   # destination, source, EtherType
FIFO_WORDS = 512                    # the TX FIFO of a loadable engine
MAX_LINE_BYTES = 4 * (FIFO_WORDS - 1)                     # the header word and then the line bytes
MAX_FRAME_BYTES = MAX_LINE_BYTES - len(PREAMBLE) - 1      # the frame with its FCS: 2036, more than the 1518 of the standard
BROADCAST = bytes([0xFF] * 6)
DEFAULT_SOURCE = bytes([0x02, 0x00, 0x00, 0x00, 0x00, 0x01])     # locally administered, unicast
DEFAULT_ETHER_TYPE = 0x88B5          # IEEE 802 local experimental EtherType

MAC_ENGINE = 0
GO_FLAGS = 0x01                     # IRQ flag 0: what EthMacTX waits for
# PioLoad.py arguments (the Makefile has the same strings, PioEthernetTest.py checks that)
# TXD = pins 8-11 (OUT), TX_EN = pin 12 (side-set), TX_CLK = pin 13 (IN base); full speed, autopull at 32
MAC_TX_LOAD_ARGS = ("--clkDiv 1 --inBase 13 --outBase 8 --outCount 4 --sideBase 12 --outShift right --autoPull 32 "
                    "--pinsOutInit 0x0 --pinsDirInit 0x1F00")


class EthernetError(Exception):
    pass


def fcs(frame):
    """The frame check sequence of the frame (without its FCS): CRC-32, least significant byte first."""
    return zlib.crc32(frame).to_bytes(4, "little")


def fcsOk(frameWithFcs):
    """True when the last 4 bytes are the good FCS of the rest."""
    return len(frameWithFcs) >= 4 and zlib.crc32(frameWithFcs) == FCS_RESIDUE


def ethernetFrame(payload, dst=BROADCAST, src=DEFAULT_SOURCE, etherType=DEFAULT_ETHER_TYPE):
    """A frame with its FCS: the header, the payload padded with zeros to MIN_PAYLOAD bytes, the FCS."""
    if len(dst) != 6 or len(src) != 6:
        raise EthernetError("a MAC address is 6 bytes")
    if not 0 <= etherType <= 0xFFFF:
        raise EthernetError(f"EtherType {etherType:#x} is not 16 bits")
    frame = dst + src + etherType.to_bytes(2, "big") + payload + bytes(max(0, MIN_PAYLOAD - len(payload)))
    return withFcs(frame)


def withFcs(frame):
    """The frame bytes as given (no padding) with their FCS; refuses a frame the FIFO cannot hold."""
    if len(frame) + 4 > MAX_FRAME_BYTES:
        raise EthernetError(f"a frame of {len(frame) + 4} bytes with its FCS does not fit the TX FIFO (at most {MAX_FRAME_BYTES})")
    return frame + fcs(frame)


def lineBytes(frameWithFcs):
    """What the MAC sends: preamble, SFD, the frame and its FCS."""
    return PREAMBLE + bytes([SFD]) + frameWithFcs


def nibbles(data):
    """The MII nibbles of the bytes, in the order they go out: the low nibble of each byte first."""
    return [n for b in data for n in (b & 0xF, b >> 4)]


def macWords(frameWithFcs):
    """The TX words of one frame for EthMacTX: the number of nibbles - 1, then the line bytes four to a word, little
    endian, the last word padded with zeros."""
    data = lineBytes(frameWithFcs)
    if len(data) > MAX_LINE_BYTES:
        raise EthernetError(f"{len(data)} line bytes do not fit the TX FIFO (at most {MAX_LINE_BYTES})")
    padded = data + bytes(-len(data) % 4)
    return [2 * len(data) - 1] + [int.from_bytes(padded[i:i + 4], "little") for i in range(0, len(padded), 4)]


def dataFrames(words):
    """The words in data frames for the MAC's engine, up to MAX_DATA_WORDS each."""
    return [buildDataFrame(words[i:i + MAX_DATA_WORDS], MAC_ENGINE) for i in range(0, len(words), MAX_DATA_WORDS)]


def goFrame():
    """The IRQ frame that starts the frame waiting in the MAC's FIFO (sets flag 0; engine 0 acknowledges it)."""
    return buildIrqFrame(GO_FLAGS, MAC_ENGINE)


def parseLine(lineNibbles):
    """The inverse of nibbles(lineBytes(...)): checks the preamble and SFD and returns the frame with its FCS.
    Raises EthernetError when the nibbles are not a whole number of bytes or the start is not 55 x 7, D5."""
    if len(lineNibbles) % 2:
        raise EthernetError(f"{len(lineNibbles)} nibbles: not whole bytes")
    data = bytes(lineNibbles[i] | lineNibbles[i + 1] << 4 for i in range(0, len(lineNibbles), 2))
    start = PREAMBLE + bytes([SFD])
    if data[:len(start)] != start:
        raise EthernetError(f"the frame starts {data[:len(start)].hex()}, not {start.hex()}")
    return data[len(start):]


def sendFrame(link, frameWithFcs, timeout=2.0):
    """Pushes the frame's words to the MAC, then the go."""
    for frame in dataFrames(macWords(frameWithFcs)):
        sendWithResend(link, frame, "Ethernet frame words", timeout, MAC_ENGINE)
    sendWithResend(link, goFrame(), "Ethernet go", timeout, MAC_ENGINE)


def loadPrograms(port):
    """Loads EthMacTX on engine 0 with PioLoad.py; exits with its message on failure."""
    command = [sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAM_DIR / "EthMacTX.pio"), "--port", port] + MAC_TX_LOAD_ARGS.split()
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        sys.exit(f"loading EthMacTX.pio failed: {result.stderr.strip() or result.stdout.strip()}")


# the frames of the simulation script (PioLoadTopEthernetTb.cpp): a short frame (padded to the minimum), and a long one
# with an odd number of bytes that needs two data frames and ends in the middle of a word
def simFrames():
    short = ethernetFrame(b"PioEthernet", etherType=DEFAULT_ETHER_TYPE)
    long = ethernetFrame(bytes((i * 7 + 3) & 0xFF for i in range(301)), dst=bytes.fromhex("001122334455"),
                         etherType=0x0800)
    return [short, long]


def writeScript(prefix):
    """Writes <prefix><k>.hex, the data frames of every simulation frame in turn, <prefix>go.hex, the go frame,
    <prefix>go1.hex, the same IRQ frame addressed to engine 1 (the flags are shared, engine 1 acknowledges it), and
    <prefix>frames.txt, one line per frame: the number of its data frames and its nibbles on the line (hex digits)."""
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    lines, k = [], 0
    for frame in simFrames():
        chunks = dataFrames(macWords(frame))
        for chunk in chunks:
            Path(f"{prefix}{k}.hex").write_text(frameToHex(chunk))
            k += 1
        lines.append(f"{len(chunks)} {''.join(f'{n:x}' for n in nibbles(lineBytes(frame)))}\n")
    Path(f"{prefix}go.hex").write_text(frameToHex(goFrame()))
    Path(f"{prefix}go1.hex").write_text(frameToHex(buildIrqFrame(GO_FLAGS, 1)))
    Path(f"{prefix}frames.txt").write_text("".join(lines))
    return k


def macAddress(text):
    data = bytes.fromhex(text.replace(":", "").replace("-", ""))
    if len(data) != 6:
        raise argparse.ArgumentTypeError(f"{text}: a MAC address is 6 bytes")
    return data


def buildParser():
    parser = argparse.ArgumentParser(description="10BASE-T frames through the FPGA's PHY and transmit MAC")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p):
        p.add_argument("--port", required=True, help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=115200)

    p = sub.add_parser("load", help="load the MAC (engine 0)")
    common(p)
    p = sub.add_parser("send", help="send one frame")
    common(p)
    p.add_argument("payload", nargs="?", default="", help="payload bytes (hex)")
    p.add_argument("--dst", type=macAddress, default=BROADCAST, help="destination MAC (default broadcast)")
    p.add_argument("--src", type=macAddress, default=DEFAULT_SOURCE, help=f"source MAC (default {DEFAULT_SOURCE.hex(':')})")
    p.add_argument("--type", type=lambda t: int(t, 16), default=DEFAULT_ETHER_TYPE, help=f"EtherType, hex (default {DEFAULT_ETHER_TYPE:04x})")
    p.add_argument("--raw", help="the whole frame without its FCS (hex), sent as it is: no header, no padding")
    p.add_argument("--count", type=int, default=1, help="send the frame this many times")
    p = sub.add_parser("script", help="write the simulation frames")
    p.add_argument("--dry-run", required=True, metavar="PREFIX")
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "script":
        count = writeScript(args.dry_run)
        print(f"wrote {count} data frame(s), {args.dry_run}go.hex, {args.dry_run}go1.hex and {args.dry_run}frames.txt")
        return 0
    if args.command == "load":
        loadPrograms(args.port)
        print("loaded EthMacTX on engine 0")
        return 0
    try:
        if args.raw is not None:
            frame = withFcs(bytes.fromhex(args.raw))
        else:
            frame = ethernetFrame(bytes.fromhex(args.payload), args.dst, args.src, args.type)
        with Link.open(args.port, args.baud) as link:
            for _ in range(args.count):
                sendFrame(link, frame)
        print(f"sent {args.count} frame(s) of {len(frame)} bytes with the FCS: {frame.hex()}")
    except (LinkError, EthernetError, ValueError) as error:
        sys.exit(f"error: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
