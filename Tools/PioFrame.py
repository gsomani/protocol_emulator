"""Builds and parses the frames of the FPGA host link (see docs/Site/HostLink.md#protocol).

Host to FPGA, one byte per field unless noted:
  A5 5A  01  len  <43 configuration bytes>  <len x 2 bytes, little endian>  checksum   load a program
  A5 5A  02  n    <n x 4 bytes, little endian>                              checksum   push n words to the TX FIFO
  A5 5A  03  01   <flags> 00 00 00                                          checksum   set IRQ flags (bit n = flag n; shared by both engines)
FPGA to host:
  A5 5A  81  01   status                                                   checksum   acknowledgement
  A5 5A  82  n    <n x 4 bytes, little endian>                              checksum   words from the RX FIFO
The loader has two engines. A frame for engine 1 has 10h added to its type (11, 12, 13) and the answers about
engine 1 do too (91, 92); engine 0 frames are the ones above.
The checksum makes the sum of every byte from the type through the checksum
equal 0 modulo 256. The configuration byte order is documented in
src/Pio/PioConfigRegs.sv and docs/Site/HostLink.md#configRegs.
"""

import json
import os
import re
from dataclasses import dataclass
from pathlib import Path

from PioCrcModel import CrcConfig, engineWords

MAGIC = bytes([0xA5, 0x5A])
TYPE_LOAD = 0x01
TYPE_DATA = 0x02
TYPE_IRQ = 0x03
RESP_ACK = 0x81
RESP_DATA = 0x82
ENGINE_BIT = 0x10      # added to a frame type (both ways) for engine 1
ENGINES = 2
PROG_ADDR_BITS = 6      # the same as PROG_ADDR_BITS in src/Interfaces/PioIsaPkg.sv (PioFrameTest.py checks that)
MAX_WORDS = 1 << PROG_ADDR_BITS     # instruction words in a load frame: the engine's program memory (silicon has 32; more needs relativeJumps)
SILICON_WORDS = 32
# The target the frames are for: the environment variable PIO_TARGET, "fpga" (the default) or "asic". Every tool takes
# the clock and the frame sizes from here, so PIO_TARGET=asic makes the same tools build frames for the chip.
#   CLOCK_HZ            the engines' clock: the FPGA board's 27 MHz (Fpga/PioLoadTop.sv), the ASIC's 30 MHz (src/PioAsicTop.sv)
#   MAX_DATA_WORDS      the longest data frame the loader takes: 64 on the FPGA (512-word FIFOs); on the ASIC MAX_FRAME_WORDS
#   DEFAULT_DATA_WORDS  what the protocol tools group by: 8 (groups also fit the 8-word FIFO of the small test bench). On
#                       the ASIC a group goes as frames of at most MAX_DATA_WORDS (buildDataFrames), each sent when the one
#                       before is acknowledged
# The ASIC's clock and frame size are read from tt_um_pioEmulator's parameters (CLK_HZ, MAX_FRAME_WORDS), so the frames,
# the testbenches' frames (AsicFrames.py) and the host tools follow the RTL.
ASIC_TOP = Path(__file__).resolve().parent.parent / "src/PioAsicTop.sv"


def asicParameter(name):
    """The default of `parameter int <name>` in src/PioAsicTop.sv."""
    match = re.search(rf"parameter\s+int\s+{name}\s*=\s*([\d_]+)", ASIC_TOP.read_text())
    if not match:
        raise ValueError(f"{ASIC_TOP}: no parameter int {name}")
    return int(match.group(1).replace("_", ""))


TARGETS = {"fpga": (27_000_000, 64, 8), "asic": (asicParameter("CLK_HZ"), asicParameter("MAX_FRAME_WORDS"), 8)}
TARGET = os.environ.get("PIO_TARGET", "fpga")
# The host link's baud rate (8N1): the chip's BAUD for PIO_TARGET=asic, 115200 for the FPGA build; PIO_BAUD sets it (the FPGA at 3 Mbaud:
# make fastUartTop, PIO_BAUD=3000000). The --baud option of each tool defaults to it.
LINK_BAUD = int(os.environ.get("PIO_BAUD") or (asicParameter("BAUD") if TARGET == "asic" else 115200))
if TARGET not in TARGETS:
    raise ValueError(f"PIO_TARGET is {TARGET!r}: one of {', '.join(TARGETS)}")
CLOCK_HZ, MAX_DATA_WORDS, DEFAULT_DATA_WORDS = TARGETS[TARGET]
HEADER_BYTES = 43        # 26 settings of the engine, then 17 of its CRC unit

STATUS_NAMES = {0: "ok", 1: "bad checksum", 2: "bad frame type", 3: "bad length",
                4: "timeout", 5: "engine not running", 6: "TX FIFO full"}


@dataclass
class ProgramMeta:
    """What the assembler reports about a program (Build/<Name>.hex and .json)."""
    words: list
    wrapBottom: int = 0
    wrapTop: int = 31
    sideSetCount: int = 0       # includes the enable bit when optional
    sideSetOpt: bool = False
    sideSetPindirs: bool = False
    origin: int = -1            # -1 when the program has no .origin
    relativeJumps: bool = False  # JMP's field is a signed offset from the jump (programs longer than 32 words); PioToHex --relative


@dataclass
class LoadConfig:
    """Runtime settings of the state machine (what the Pico SDK sets in C)."""
    clkDiv: float = 1.0
    inBase: int = 0
    outBase: int = 0
    outCount: int = 0
    setBase: int = 0
    setCount: int = 0
    sideBase: int = 0
    jmpPin: int = 0
    inShiftRight: bool = True
    outShiftRight: bool = True
    autoPush: int = 0           # threshold in bits (1..32); 0 = autopush off
    autoPull: int = 0           # threshold in bits (1..32); 0 = autopull off
    statusSel: int = 0
    statusN: int = 0
    pinsOutInit: int = 0
    pinsDirInit: int = 0
    padOeInvert: int = 0        # bit n = 1: pad n drives when its direction bit is 0 (open drain)
    # the CRC unit (src/Pio/PioCrc.sv, Tools/PioCrcModel.py); it only acts when a program feeds it (crcFeedIn / crcFeedOut) and switches it on (set crc). The numbers are the
    # CRC's own, as a catalogue gives them; configBytes converts them to the engine's domain (PioCrcModel.engineWords). Only shifts of 1, 2, 4 and 8 bits feed it.
    crcWidth: int = 32          # 1..32 bits
    crcPoly: int = 0            # reflected form when crcReflected
    crcInit: int = 0
    crcXorOut: int = 0
    crcResidue: int = 0         # what the register holds after the data and a good CRC: the status `CRC good` (statusSel 2)
    crcReflected: bool = False
    crcFeedIn: bool = False
    crcFeedOut: bool = False


def loadMeta(prefix):
    """Reads <prefix>.hex and <prefix>.json written by PioToHex."""
    with open(prefix + ".hex") as hexFile:
        words = [int(line, 16) for line in hexFile.read().split()]
    with open(prefix + ".json") as jsonFile:
        info = json.load(jsonFile)
    if info["words"] != len(words):
        raise ValueError(f"{prefix}: .json says {info['words']} words, .hex has {len(words)}")
    return ProgramMeta(words, info["wrapBottom"], info["wrapTop"], info["sideSetCount"],
                       info["sideSetOpt"], info["sideSetPindirs"], info["origin"], info.get("relativeJumps", False))


def encodeClkDiv(divide):
    """Splits a divider into the 16-bit integer and 8-bit fraction fields."""
    if not 1 <= divide < 65536:
        raise ValueError(f"clkDiv {divide} must be at least 1 and below 65536")
    whole = int(divide)
    frac = round((divide - whole) * 256)
    if frac == 256:
        whole, frac = whole + 1, 0
    return whole, frac


def checkRange(name, value, low, high):
    if not low <= value <= high:
        raise ValueError(f"{name} {value} must be in {low}..{high}")
    return value


def thresholdField(name, bits):
    """(enabled, 5-bit field) for an autopush/autopull threshold; 32 is encoded as 0."""
    checkRange(name, bits, 0, 32)
    return bits != 0, bits % 32


def configBytes(meta, cfg):
    """The 43 configuration bytes, in the order of PioConfigRegs."""
    divInt, divFrac = encodeClkDiv(cfg.clkDiv)
    pushOn, pushField = thresholdField("autoPush", cfg.autoPush)
    pullOn, pullField = thresholdField("autoPull", cfg.autoPull)
    sideSet = (checkRange("sideSetCount", meta.sideSetCount, 0, 5)
               | (int(meta.sideSetOpt) << 3) | (int(meta.sideSetPindirs) << 4) | (int(meta.relativeJumps) << 5))
    shiftFlags = (int(cfg.inShiftRight) | (int(cfg.outShiftRight) << 1)
                  | (int(pushOn) << 2) | (int(pullOn) << 3))
    statusSel = checkRange("statusSel", cfg.statusSel, 0, 2)
    status = (statusSel & 1) | (checkRange("statusN", cfg.statusN, 0, 15) << 1) | ((statusSel >> 1) << 5)
    width = checkRange("crcWidth", cfg.crcWidth, 1, 32)
    crcCtl = (int(cfg.crcReflected) << 5) | (int(cfg.crcFeedIn) << 6) | (int(cfg.crcFeedOut) << 7)
    for name, value in (("crcPoly", cfg.crcPoly), ("crcInit", cfg.crcInit), ("crcXorOut", cfg.crcXorOut), ("crcResidue", cfg.crcResidue)):
        checkRange(name, value, 0, (1 << width) - 1)
    crcWords = engineWords(CrcConfig(width, cfg.crcPoly, cfg.crcInit, cfg.crcXorOut, cfg.crcResidue, cfg.crcReflected))
    out = [
        checkRange("wrapBottom", meta.wrapBottom, 0, MAX_WORDS - 1),
        checkRange("wrapTop", meta.wrapTop, 0, MAX_WORDS - 1),
        sideSet,
        divInt & 0xFF, divInt >> 8, divFrac,
        checkRange("inBase", cfg.inBase, 0, 31),
        checkRange("outBase", cfg.outBase, 0, 31),
        checkRange("outCount", cfg.outCount, 0, 32),
        checkRange("setBase", cfg.setBase, 0, 31),
        checkRange("setCount", cfg.setCount, 0, 5),
        checkRange("sideBase", cfg.sideBase, 0, 31),
        checkRange("jmpPin", cfg.jmpPin, 0, 31),
        shiftFlags, pushField, pullField,
    ]
    for name, value in (("pinsOutInit", cfg.pinsOutInit), ("pinsDirInit", cfg.pinsDirInit)):
        out += list(checkRange(name, value, 0, 0xFFFFFFFF).to_bytes(4, "little"))
    out.append(status)
    out.append(checkRange("padOeInvert", cfg.padOeInvert, 0, 0xFF))
    out.append(crcCtl)
    for word in crcWords:
        out += list(word.to_bytes(4, "little"))
    assert len(out) == HEADER_BYTES
    return bytes(out)


def engineType(kind, engine):
    """The type byte of a frame of `kind` for the engine (0 or 1)."""
    return kind | (ENGINE_BIT * checkRange("engine", engine, 0, ENGINES - 1))


def buildFrame(meta, cfg, engine=0):
    """Returns the complete frame for loading `meta` with settings `cfg` into the engine."""
    if not 1 <= len(meta.words) <= MAX_WORDS:
        raise ValueError(f"program has {len(meta.words)} words; the loader takes 1..{MAX_WORDS}")
    if len(meta.words) > SILICON_WORDS and not meta.relativeJumps:
        raise ValueError(f"program has {len(meta.words)} words: more than {SILICON_WORDS} needs relative jumps (assemble with PioToHex --relative)")
    if meta.origin not in (-1, 0):
        raise ValueError(f"program is assembled for origin {meta.origin}; the loader writes at address 0")
    body = bytes([engineType(TYPE_LOAD, engine), len(meta.words)]) + configBytes(meta, cfg)
    for word in meta.words:
        body += checkRange("instruction word", word, 0, 0xFFFF).to_bytes(2, "little")
    checksum = (-sum(body)) & 0xFF
    return MAGIC + body + bytes([checksum])


def frameToHex(frame):
    """One byte per line, for $readmemh."""
    return "".join(f"{b:02x}\n" for b in frame)


def buildDataFrame(words, engine=0):
    """Frame that pushes 32-bit `words` into the TX FIFO of the engine."""
    if not 1 <= len(words) <= MAX_DATA_WORDS:
        raise ValueError(f"a data frame takes 1..{MAX_DATA_WORDS} words, got {len(words)}")
    body = bytes([engineType(TYPE_DATA, engine), len(words)])
    for word in words:
        body += checkRange("data word", word, 0, 0xFFFFFFFF).to_bytes(4, "little")
    return MAGIC + body + bytes([(-sum(body)) & 0xFF])


def buildIrqFrame(flags, engine=0):
    """Frame that sets IRQ flags (bit n = flag n). The two engines share the flags, so `engine` only says which one
    acknowledges it."""
    body = bytes([engineType(TYPE_IRQ, engine), 1, checkRange("IRQ flags", flags, 0, 0xFF), 0, 0, 0])
    return MAGIC + body + bytes([(-sum(body)) & 0xFF])


def parseDataFrame(frame):
    """The words of a data frame: the inverse of buildDataFrame."""
    return [int.from_bytes(frame[4 + 4 * i:8 + 4 * i], "little") for i in range(frame[3])]


def buildDataFrames(words, engine=0, maxWords=None):
    """The data frames that push `words` in order, at most maxWords each (default MAX_DATA_WORDS: one frame on the FPGA for up to
    64 words, frames of 64 on the ASIC too), as one byte string, the frames back to back. A testbench sends them one at a time, each
    when the one before is acknowledged (HostLink.h sendSlot)."""
    size = maxWords or MAX_DATA_WORDS
    words = list(words)
    return b"".join(buildDataFrame(words[i:i + size], engine) for i in range(0, len(words), size))


def writeFrames(prefix, frames):
    """Writes each frame to <prefix><n>.hex (the files the simulation testbenches read), making the directory; returns how many."""
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    for i, frame in enumerate(frames):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(frame))
    return len(frames)


def parseResponses(data):
    """Splits bytes from the FPGA into frames.

    Returns (frames, rest): frames is a list of (type, payload), the type 81 or 82 (91 or 92 from engine 1), with payload =
    [status] for an acknowledgement or the list of 32-bit words for RX data;
    rest is the unparsed tail (a frame still arriving). Bytes that do not start
    a valid frame (noise, a bad checksum) are skipped one at a time to resync.
    """
    frames, i = [], 0
    while True:
        i = data.find(MAGIC, i)
        if i < 0:
            return frames, (data[-1:] if data[-1:] == MAGIC[:1] else b"")
        if len(data) - i < 4:
            return frames, data[i:]
        kind, count = data[i + 2], data[i + 3]
        base = kind & ~ENGINE_BIT
        if base == RESP_ACK and count == 1:
            size = 6
        elif base == RESP_DATA and 1 <= count <= MAX_DATA_WORDS:
            size = 5 + 4 * count
        else:
            i += 1
            continue
        if len(data) - i < size:
            return frames, data[i:]
        if sum(data[i + 2:i + size]) % 256 != 0:
            i += 1
            continue
        body = data[i + 4:i + size - 1]
        payload = [body[0]] if base == RESP_ACK else [
            int.from_bytes(body[4 * k:4 * k + 4], "little") for k in range(count)]
        frames.append((kind, payload))
        i += size
