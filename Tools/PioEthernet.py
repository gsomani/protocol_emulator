#!/usr/bin/env python3
"""10BASE-T frames through the chip's PHY (src/Ethernet; on the board ChipFpgaTop, the same design): the transmit MAC on
engine 0 (Fpga/Ethernet/EthMacTX.pio) and the receive MAC on engine 1 (EthMacRXFcs.pio, with its FIFOs joined).

  PioEthernet.py load --port /dev/ttyUSB1                       load EthMacTX on engine 0 and EthMacRXFcs on engine 1
  PioEthernet.py load rx --port /dev/ttyUSB1                    only the receiver (or tx: only the transmitter)
  PioEthernet.py send 48656c6c6f --port /dev/ttyUSB1            send one frame with this payload (hex; padded to 46 bytes)
  PioEthernet.py send 48656c6c6f --dst 001122334455 --type 0800 --port /dev/ttyUSB1
  PioEthernet.py send --raw ffffffffffff02...  --port ...       send these frame bytes as they are (the FCS is added)
  PioEthernet.py receive 2 --port /dev/ttyUSB1                 print the next 2 frames the receiver gets, with their FCS check
  PioEthernet.py loopback 10 --port /dev/ttyUSB1                send 10 frames, each must come back through the receiver
  PioEthernet.py decode --file Build/EthernetRxWords.txt        the frames in RX words saved by the simulation (hex, one a line)
  PioEthernet.py script --dry-run Build/Frames/Eth_             write the frames of the simulation (PioAsicEthernetTb)

A frame on the line is the preamble (55 x 7), the SFD (D5), the frame (destination, source, EtherType, payload of at
least 46 bytes) and its FCS: the CRC-32 of the frame, least significant byte first. The MAC sends every byte low
nibble first. What the engine gets is a header word (the number of nibbles - 1) and then the line bytes, four to a
word, little endian (macWords).

The host link is about four times slower than the line, so the MAC waits until the whole frame is in its TX FIFO
(64 words on the chip: frames up to MAX_FRAME_BYTES, 244 bytes with the FCS): the tool pushes the words in a data frame,
then sets IRQ flag 0 with a host-link IRQ frame (goFrame), which starts the MAC.

The receiver gives one record of RECORD_WORDS words per frame (the format is in EthMacRXFcs.pio): the frame's first
252 bytes, eight nibbles to a word, then a status word with the FCS check of the whole frame, done by the engine's CRC
unit. RecordDecoder turns records back into frames (ReceivedFrame). The PHY passes on what follows the SFD: the frame and
its FCS. A frame longer than 252 bytes arrives cut (ReceivedFrame.cut), its FCS still checked.
"""

import argparse
import subprocess
import sys
import zlib
from dataclasses import dataclass
from pathlib import Path

from PioFrame import LINK_BAUD, MAX_DATA_WORDS, buildDataFrame, buildIrqFrame, frameToHex
from PioLink import Link, LinkError, sendWithResend

TOOLS = Path(__file__).resolve().parent
PROGRAM_DIR = TOOLS.parent / "Fpga" / "Ethernet"

PREAMBLE = bytes([0x55] * 7)
SFD = 0xD5
FCS_RESIDUE = 0x2144DF1C            # zlib.crc32 of a frame followed by its good FCS
MIN_PAYLOAD = 46                    # a shorter payload is padded with zeros (a frame of 64 bytes with its FCS)
HEADER_BYTES = 14                   # destination, source, EtherType
FIFO_WORDS = 64                     # the chip's TX FIFO (FIFO_DEPTH of src/PioAsicTop.sv): the board's ChipFpgaTop is the same
MAX_LINE_BYTES = 4 * (FIFO_WORDS - 1)                     # the header word and then the line bytes: 252
MAX_FRAME_BYTES = MAX_LINE_BYTES - len(PREAMBLE) - 1      # the frame with its FCS: 244
BROADCAST = bytes([0xFF] * 6)
DEFAULT_SOURCE = bytes([0x02, 0x00, 0x00, 0x00, 0x00, 0x01])     # locally administered, unicast
DEFAULT_ETHER_TYPE = 0x88B5          # IEEE 802 local experimental EtherType

MAC_ENGINE = 0
RX_ENGINE = 1
GO_FLAGS = 0x01                     # IRQ flag 0: what EthMacTX waits for
# PioLoad.py arguments (the Makefile has the same strings, PioEthernetTest.py checks that)
# TXD = pins 8-11 (OUT), TX_EN = pin 12 (side-set), TX_CLK = pin 13 (IN base); full speed, autopull at 32
MAC_TX_LOAD_ARGS = ("--clkDiv 1 --inBase 13 --outBase 8 --outCount 4 --sideBase 12 --outShift right --autoPull 32 "
                    "--pinsOutInit 0x0 --pinsDirInit 0x1F00")
# RXD = pins 14-17, RX_DV = 18 (JMP pin), RX_CLK = 19: IN base 14; shift right, no autopush; no outputs; the FIFOs joined
# (the RX FIFO is the TX FIFO's 64 words); STATUS = the CRC check, the CRC unit set for CRC-32 and fed by IN
MAC_RX_LOAD_ARGS = ("--engine 1 --clkDiv 1 --inBase 14 --jmpPin 18 --inShift right --pinsDirInit 0x0 --joinRx --statusSel 2 "
                    "--crcWidth 32 --crcPoly 0xEDB88320 --crcInit 0xFFFFFFFF --crcXorOut 0xFFFFFFFF --crcResidue 0xDEBB20E3 "
                    "--crcReflected --crcFeed in")
RECORD_WORDS = 64                   # EthMacRXFcs: a record per frame, as long as the joined FIFO
DATA_WORDS = RECORD_WORDS - 1       # then the status word
NIBBLES_PER_WORD = 8
MAX_STORED_BYTES = DATA_WORDS * NIBBLES_PER_WORD // 2     # 252: the rest of a longer frame is not stored
CRC_RESIDUE = 0xDEBB20E3            # the CRC-32 register (reflected, before xorOut) after a frame and its good FCS
CUT = 15                            # bits 3:0 of the status of a cut frame
WORD_BITS = 32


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


def frameBytes(frameNibbles):
    """The bytes of received nibbles (the low nibble of each byte first); refuses an odd number (a dribble nibble)."""
    if len(frameNibbles) % 2:
        raise EthernetError(f"{len(frameNibbles)} nibbles: not whole bytes")
    return bytes(frameNibbles[i] | frameNibbles[i + 1] << 4 for i in range(0, len(frameNibbles), 2))


def crcGood(frameNibbles):
    """What the receiver's CRC unit says of these nibbles: CRC-32, fed a bit at a time, low bit of each nibble first, ends at
    the residue (the frame followed by its good FCS)."""
    crc = 0xFFFFFFFF
    for n in frameNibbles:
        for i in range(4):
            feedback = (crc ^ (n >> i)) & 1
            crc >>= 1
            if feedback:
                crc ^= 0xEDB88320
    return crc == CRC_RESIDUE


def nibbleWord(group):
    """A word of up to eight nibbles as EthMacRXFcs pushes it (shift right): the first nibble lowest of the group, the group at
    the top of the word."""
    word = 0
    for j, n in enumerate(group):
        word |= n << (WORD_BITS - 4 * len(group) + 4 * j)
    return word


def rxRecord(frameNibbles):
    """The record EthMacRXFcs pushes for a frame of these nibbles: a model of the program, for the tests."""
    whole, rest = divmod(len(frameNibbles), NIBBLES_PER_WORD)
    cut = whole > DATA_WORDS or (whole == DATA_WORDS and rest)
    groups = [frameNibbles[i:i + NIBBLES_PER_WORD] for i in range(0, NIBBLES_PER_WORD * min(whole, DATA_WORDS), NIBBLES_PER_WORD)]
    if not cut and rest:
        groups.append(frameNibbles[NIBBLES_PER_WORD * whole:])
    data = [nibbleWord(g) for g in groups]
    lastField = CUT if cut else NIBBLES_PER_WORD - 1 - rest
    padding = DATA_WORDS - len(data)
    status = lastField | padding << 4 | int(crcGood(frameNibbles)) << 10
    return data + [0] * padding + [status]


@dataclass
class ReceivedFrame:
    """A frame as the receiver gave it: its nibbles (the first 504 at most), whether it was longer (cut) and the CRC unit's
    check of the whole frame."""
    nibbles: list
    cut: bool
    fcsGood: bool

    def data(self):
        return frameBytes(self.nibbles)


def decodeRecord(words):
    """The frame of one record (RECORD_WORDS words); raises EthernetError when the record is not well formed."""
    if len(words) != RECORD_WORDS:
        raise EthernetError(f"a record is {RECORD_WORDS} words, not {len(words)}")
    status = words[-1]
    lastField, padding, good = status & 0xF, (status >> 4) & 0x3F, (status >> 10) & 1
    if status >> 11:
        raise EthernetError(f"status {status:08x}: bits 31:11 not zero")
    if lastField == CUT:
        if padding:
            raise EthernetError(f"status {status:08x}: a cut frame with padding")
        nibblesOut = [(w >> (4 * j)) & 0xF for w in words[:DATA_WORDS] for j in range(NIBBLES_PER_WORD)]
        return ReceivedFrame(nibblesOut, True, bool(good))
    if lastField >= NIBBLES_PER_WORD:
        raise EthernetError(f"status {status:08x}: bits 3:0 are {lastField}")
    stored = DATA_WORDS - padding
    if any(words[stored:DATA_WORDS]):
        raise EthernetError("a padding word is not zero")
    rest = NIBBLES_PER_WORD - 1 - lastField
    if rest and not stored:
        raise EthernetError(f"status {status:08x}: nibbles of a last word, but no word")
    whole = stored - (1 if rest else 0)
    nibblesOut = [(w >> (4 * j)) & 0xF for w in words[:whole] for j in range(NIBBLES_PER_WORD)]
    if rest:
        last = words[whole]
        if last & ((1 << (WORD_BITS - 4 * rest)) - 1):
            raise EthernetError(f"last word {last:08x}: bits below its {rest} nibble(s)")
        nibblesOut += [(last >> (WORD_BITS - 4 * rest + 4 * j)) & 0xF for j in range(rest)]
    return ReceivedFrame(nibblesOut, False, bool(good))


class RecordDecoder:
    """Turns the receiver's words into frames: feed() takes one word and returns the frames it ended (at most one)."""

    def __init__(self):
        self.words = []

    def feed(self, word):
        self.words.append(word)
        if len(self.words) < RECORD_WORDS:
            return []
        record, self.words = self.words, []
        return [decodeRecord(record)]


def describeFrame(frame):
    """One line about a received frame: its bytes, whether it was cut and whether the FCS is good."""
    try:
        data = frame.data()
    except EthernetError as error:
        return False, f"{error}: {''.join(f'{n:x}' for n in frame.nibbles)}"
    size = f"the first {len(data)} bytes of a longer frame" if frame.cut else f"{len(data)} bytes"
    return frame.fcsGood, f"{size}, FCS {'good' if frame.fcsGood else 'BAD'}: {data.hex()}"


def receiveFrames(link, count, timeout=10.0):
    """The next `count` frames the receiver gets (ReceivedFrame)."""
    decoder, frames = RecordDecoder(), []
    while len(frames) < count:
        frames += decoder.feed(link.readWords(1, timeout, RX_ENGINE)[0])
    return frames


def frameProblem(sent, back):
    """What is wrong with a frame that came back (None when nothing): the bytes the receiver stored must be the frame's
    first ones (all of it when it was not cut) and the FCS of the whole frame good."""
    try:
        data = back.data()
    except EthernetError as error:
        return str(error)
    expected = sent[:MAX_STORED_BYTES] if back.cut else sent
    if data != expected or back.cut != (len(sent) > MAX_STORED_BYTES):
        return f"sent {sent.hex()}, got {data.hex()}{' (cut)' if back.cut else ''}"
    if not back.fcsGood:
        return "bad FCS"
    return None


def loopback(link, frames, timeout=10.0):
    """Sends each frame and reads one frame back through the receiver (TD wired to RD); returns the problems, one string
    each (empty when every frame came back unchanged with a good FCS). On one link, so no RX word is lost between them."""
    problems = []
    for n, frame in enumerate(frames):
        sendFrame(link, frame)
        problem = frameProblem(frame, receiveFrames(link, 1, timeout)[0])
        if problem:
            problems.append(f"frame {n}: {problem}")
    return problems


LOOPBACK_SIZES = (26, 47, 64, 65, 101, 128, 200, MAX_FRAME_BYTES)    # bytes with the FCS: short, the minimum, odd, the most


def loopbackFrames(count):
    """Test frames for loopback, LOOPBACK_SIZES bytes in turn with their FCS (a loopback does not need the minimum of 64):
    a counter and a changing pattern in the payload."""
    frames = []
    for n in range(count):
        size = LOOPBACK_SIZES[n % len(LOOPBACK_SIZES)]
        head = BROADCAST + DEFAULT_SOURCE + DEFAULT_ETHER_TYPE.to_bytes(2, "big") + n.to_bytes(4, "big")
        frames.append(withFcs(head + bytes((n + 5 * i) & 0xFF for i in range(size - 4 - len(head)))))
    return frames


def sendFrame(link, frameWithFcs, timeout=2.0):
    """Pushes the frame's words to the MAC, then the go."""
    for frame in dataFrames(macWords(frameWithFcs)):
        sendWithResend(link, frame, "Ethernet frame words", timeout, MAC_ENGINE)
    sendWithResend(link, goFrame(), "Ethernet go", timeout, MAC_ENGINE)


PROGRAMS = {"tx": ("EthMacTX.pio", MAC_TX_LOAD_ARGS), "rx": ("EthMacRXFcs.pio", MAC_RX_LOAD_ARGS)}


def loadPrograms(port, baud, which=("tx", "rx")):
    """Loads EthMacTX (engine 0) and/or EthMacRXFcs (engine 1) with PioLoad.py; exits with its message on failure."""
    for name in which:
        program, args = PROGRAMS[name]
        command = [sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAM_DIR / program), "--port", port, "--baud", str(baud)] + args.split()
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        if result.returncode != 0:
            sys.exit(f"loading {program} failed: {result.stderr.strip() or result.stdout.strip()}")


def badFcs(frameWithFcs):
    """The frame with the last bit of its FCS flipped."""
    return frameWithFcs[:-1] + bytes([frameWithFcs[-1] ^ 0x80])


def simFrames():
    """The frames of the simulation (PioAsicEthernetTb), with their FCS: 25 bytes (short, no padding: a
    loopback does not need the minimum length), 64 (the minimum), 101 (the last word half full), 244 (the most the TX FIFO
    takes) and 70 with a bad FCS. Their nibbles end in different places of a word: 2, 0, 2, 0 and 4 left over."""
    def frame(size, dst=BROADCAST, etherType=DEFAULT_ETHER_TYPE, fill=7):
        head = dst + DEFAULT_SOURCE + etherType.to_bytes(2, "big")
        return withFcs(head + bytes((i * fill + 3) & 0xFF for i in range(size - 4 - len(head))))
    return [withFcs(BROADCAST + DEFAULT_SOURCE + DEFAULT_ETHER_TYPE.to_bytes(2, "big") + b"PioAsic"),
            frame(64, bytes.fromhex("001122334455"), 0x0800),
            frame(101, fill=11),
            frame(MAX_FRAME_BYTES, fill=13),
            badFcs(frame(70, fill=5))]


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


def decodeFile(path, expect=None):
    """Prints the frames in a file of RX words. With `expect`, the exit code says whether there were that many and the engine's FCS
    check agrees with this tool's for every frame that was not cut (it holds its FCS)."""
    decoder, frames = RecordDecoder(), []
    try:
        for line in Path(path).read_text().split():
            frames += decoder.feed(int(line, 16))
    except (OSError, ValueError, EthernetError) as error:
        sys.exit(f"error: {error}")
    disagree = 0
    for frame in frames:
        print(describeFrame(frame)[1])
        if not frame.cut and frame.fcsGood != fcsOk(frame.data()):
            disagree += 1
            print("  the engine's FCS check disagrees with the bytes")
    if decoder.words:
        print(f"{len(decoder.words)} word(s) of a record that did not end")
    if expect is not None:
        if len(frames) != expect or disagree or decoder.words:
            print(f"FAIL: want {expect} frame(s), each FCS checked as the bytes say; got {len(frames)}, {disagree} disagreeing")
            return 1
        good = sum(f.fcsGood for f in frames)
        print(f"PASS: {expect} frame(s) received ({good} with a good FCS), the engine's FCS check right for each")
    return 0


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
        p.add_argument("--baud", type=int, default=LINK_BAUD)

    p = sub.add_parser("load", help="load the transmit MAC (engine 0) and the receive MAC (engine 1)")
    common(p)
    p.add_argument("which", nargs="?", choices=["both", "tx", "rx"], default="both")
    p = sub.add_parser("send", help="send one frame")
    common(p)
    p.add_argument("payload", nargs="?", default="", help="payload bytes (hex)")
    p.add_argument("--dst", type=macAddress, default=BROADCAST, help="destination MAC (default broadcast)")
    p.add_argument("--src", type=macAddress, default=DEFAULT_SOURCE, help=f"source MAC (default {DEFAULT_SOURCE.hex(':')})")
    p.add_argument("--type", type=lambda t: int(t, 16), default=DEFAULT_ETHER_TYPE, help=f"EtherType, hex (default {DEFAULT_ETHER_TYPE:04x})")
    p.add_argument("--raw", help="the whole frame without its FCS (hex), sent as it is: no header, no padding")
    p.add_argument("--count", type=int, default=1, help="send the frame this many times")
    p = sub.add_parser("receive", help="print the next frames the receiver gets")
    common(p)
    p.add_argument("count", type=int, nargs="?", default=1)
    p.add_argument("--timeout", type=float, default=10.0, help="seconds to wait for each word")
    p = sub.add_parser("loopback", help="send frames and check each comes back through the receiver (TD wired to RD)")
    common(p)
    p.add_argument("count", type=int, nargs="?", default=10)
    p.add_argument("--timeout", type=float, default=10.0, help="seconds to wait for each word")
    p = sub.add_parser("decode", help="the frames in a file of RX words (hex, one a line)")
    p.add_argument("--file", required=True)
    p.add_argument("--expect", type=int, help="fail unless there are exactly this many frames, the engine's FCS check right for each")
    p = sub.add_parser("script", help="write the simulation frames")
    p.add_argument("--dry-run", required=True, metavar="PREFIX")
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "script":
        count = writeScript(args.dry_run)
        print(f"wrote {count} data frame(s), {args.dry_run}go.hex, {args.dry_run}go1.hex and {args.dry_run}frames.txt")
        return 0
    if args.command == "decode":
        return decodeFile(args.file, args.expect)
    if args.command == "load":
        which = ("tx", "rx") if args.which == "both" else (args.which,)
        loadPrograms(args.port, args.baud, which)
        print(" and ".join({"tx": "EthMacTX on engine 0", "rx": "EthMacRXFcs on engine 1"}[w] for w in which) + ": loaded")
        return 0
    if args.command == "loopback":
        try:
            with Link.open(args.port, args.baud) as link:
                problems = loopback(link, loopbackFrames(args.count), args.timeout)
        except (LinkError, EthernetError) as error:
            sys.exit(f"error: {error}")
        for problem in problems:
            print(problem)
        print(f"{args.count - len(problems)} of {args.count} frame(s) came back unchanged")
        return 1 if problems else 0
    if args.command == "receive":
        try:
            with Link.open(args.port, args.baud) as link:
                for frame in receiveFrames(link, args.count, args.timeout):
                    print(describeFrame(frame)[1])
        except (LinkError, EthernetError) as error:
            sys.exit(f"error: {error}")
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
