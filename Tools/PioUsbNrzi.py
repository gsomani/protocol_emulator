#!/usr/bin/env python3
"""Packets for the USB low-speed host with NRZI and bit stuffing in the PIO program: the transmitter UsbHostNrzi.pio (engine 0) and, on the other
engine, the receiver UsbHostRx.pio.

  PioUsbNrzi.py script --dry-run Build/Frames/UsbNrzi_       write the frames and the expected bus symbols of the transmitter's simulation script
  PioUsbNrzi.py enumerate --dry-run Build/Frames/UsbTwo_     write the frames and the expected RX words of a whole enumeration on both engines
  PioUsbNrzi.py load --port /dev/ttyUSB1                     load the receiver (engine 1), then the transmitter (engine 0): D+ is pad 1, D- pad 2
  PioUsbNrzi.py run --port /dev/ttyUSB1                      reset the bus, enumerate the device and poll endpoint 1 (needs `load` first)
  PioUsbNrzi.py enumerate-one --dry-run Build/Frames/UsbNrziRx_ write the frames and RX words of a whole enumeration on one engine (UsbHostNrziRx.pio)

UsbHost.pio takes line symbols, so PioUsb.py does the NRZI coding and the bit stuffing; here the host sends the bits of the packet
as they are, one byte to a TX word, and the program does both. What stays on this side is SYNC, the PID byte and its check nibble,
the CRC5 and CRC16 (the same functions as PioUsb.py) and the framing of the words:

  command word: 3:0 = the idle J bit times before the packet, minus 1; 4 = an answer is expected (the transmitter sets IRQ flag 0 when it has
                released the bus, and the receiver on the other engine listens)
  byte word:    bits 7:0 = the byte, least significant bit first on the wire; bit 8 = 1 on the last byte of the packet

The expected waveform of a packet is PioUsb.encode(packet): the program has to put exactly those symbols on the bus, each 18 clocks long.

The receiver has no command: it is woken by the flag and always listens for the same time and captures the same 8 words (RX_WORDS) of raw
symbols, which this side decodes (PioUsb.decode: NRZI, unstuffing, PID, CRC). On a time-out it pushes one word of all ones. TwoEngineUsbHost is
PioUsb.UsbHost on that pair, so the whole enumeration of PioUsb.py runs on it; TwoEngineBusModel says what the engines do with the words, so a
script of a whole enumeration can be written without the board.

UsbHostNrziRx.pio is the same transmitter with the receiver of UsbHost.pio in the same engine (42 words, relative jumps). Its command word
comes first, as in UsbHost.pio: 3:0 = idle bit times before the packet - 1, 7:4 = words to receive, 31:8 = the time-out in steps of 2 cycles;
what it receives is raw symbols, so decoding (and the CRC) stays on this side. NrziUsbHost is PioUsb.UsbHost with its primitive rebuilt for
that program, so the whole enumeration of PioUsb.py runs on it; NrziBusModel says what the program does with the words, so a script of
a whole enumeration can be written without the board.
"""

import argparse
import random
import sys
import time
from pathlib import Path

from PioFrame import MAX_DATA_WORDS, buildDataFrame, frameToHex
from PioUsb import (CLOCK_HZ, PACKET_GAP, PID_ACK, PID_DATA0, PID_DATA1, PID_IN, PID_SETUP, SYNC_BITS, TIMEOUT_WORD, Packet, RecordingLink,
                    UsbError, UsbHost, bitsOf, bytesOf, dataPacket, decode, encode, handshake, pidByte, sendWords, symbolsToWords,
                    tokenPacket, wordsToSymbols)

# the settings of the load frame (UsbHostNrzi.pio): D+ is pad 1, D- pad 2; idle J on the output register, pins released
LOAD_ARGS = ("--clkDiv 1 --inBase 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 "
             "--inShift right --outShift right --autoPull 8 --pinsOutInit 0x4 --pinsDirInit 0x0")
# and of the receiver's (UsbHostRx.pio, engine 1): it only reads
RX_LOAD_ARGS = "--engine 1 --clkDiv 1 --inBase 1 --jmpPin 1 --inShift right --autoPush 32 --pinsOutInit 0x0 --pinsDirInit 0x0"
LAST_BYTE = 1 << 8
RESET_COMMAND = 1                        # command word bit 0: a bus reset; bits 31:1 are then the cycles of SE0 less one
ANSWER_EXPECTED = 1 << 1                 # command word bit 1 of a packet
RX_WORDS = 8                             # what the receiver captures after the start of an answer: 128 symbols, a data packet of 8 bytes is 111


def packetBytes(packet):
    """SYNC, the PID byte (PID and its complement) and the payload, as the bytes the program sends."""
    return [bytesOf(SYNC_BITS)[0], pidByte(packet.pid)] + list(packet.payload)


def resetCycles(microseconds):
    """The cycles the transmitter holds SE0 for a reset of that many microseconds."""
    return round(microseconds * 1e-6 * CLOCK_HZ)


def resetWord(microseconds):
    """The command word of a bus reset: SE0 for that long (a 12 ms reset is 324000 cycles; the loop counts them down one at a time)."""
    cycles = resetCycles(microseconds)
    if not 1 <= cycles <= 1 << 31:
        raise ValueError(f"a reset of {microseconds} us is not between 1 and 2**31 cycles")
    return RESET_COMMAND | ((cycles - 1) << 1)


def commandWord(answer=False):
    """The command word of a packet: whether an answer is expected (the transmitter then sets IRQ flag 0 when it has released the bus)."""
    return ANSWER_EXPECTED if answer else 0


def packetWords(packet, answer=False):
    """The command word and one TX word per byte, for one packet."""
    data = packetBytes(packet)
    return [commandWord(answer)] + [b | (LAST_BYTE if i == len(data) - 1 else 0) for i, b in enumerate(data)]


def expectedSymbols(packet):
    """What the bus must show from the first K of SYNC to the end of the EOP."""
    return encode(packet)


def trailingStuff(packet):
    """True when the last bit sent is a stuffed 0 (the data ends in a run of 6 ones)."""
    bits = SYNC_BITS + bitsOf(bytes([pidByte(packet.pid)]) + packet.payload)
    run = 0
    for bit in reversed(bits):
        if not bit:
            break
        run += 1
    return run % 6 == 0 and run > 0


def packetsForScript(seed=7):
    """Packets that cover the program: tokens, handshakes, empty and 8-byte data, runs of ones (stuffing in the middle, and a
    stuffed 0 as the last bit)."""
    rnd = random.Random(seed)
    packets = [tokenPacket(PID_IN, 0, 0), tokenPacket(PID_SETUP, 5, 1), tokenPacket(PID_IN, 0x7F, 0xF), dataPacket(PID_DATA1, b""), handshake(PID_ACK),
               dataPacket(PID_DATA0, bytes([0xFF] * 8)), dataPacket(PID_DATA1, bytes([0x7F, 0xFE, 0x3F, 0xFC, 0x1F, 0xF8, 0x0F, 0xF0])),
               dataPacket(PID_DATA0, bytes([0x00] * 8))]
    packets += [dataPacket(PID_DATA0 if i % 2 == 0 else PID_DATA1, bytes(rnd.randrange(256) for _ in range(rnd.randrange(1, 9)))) for i in range(12)]
    # packets whose last bit is a stuffed 0: found by trying
    found = 0
    while found < 3:
        candidate = dataPacket(PID_DATA0, bytes(rnd.randrange(256) for _ in range(rnd.randrange(0, 9))))
        if trailingStuff(candidate):
            packets.append(candidate)
            found += 1
    return packets


SCRIPT_RESET_US = 12000


def scriptItems():
    """What the script sends: a bus reset, then the packets, then another reset (two resets leave the bus as it should be both times)."""
    return [("reset", SCRIPT_RESET_US)] + [("packet", p) for p in packetsForScript()] + [("reset", SCRIPT_RESET_US)]


def framesForScript(items, maxWords=MAX_DATA_WORDS):
    """The words of the items in as few data frames as the frame size allows, a packet never split."""
    frames, current = [], []
    for kind, value in items:
        words = [resetWord(value)] if kind == "reset" else packetWords(value)
        if len(current) + len(words) > maxWords:
            frames.append(current)
            current = []
        current += words
    frames.append(current)
    return frames


def writeScript(prefix):
    """<prefix><n>.hex: the data frames; <prefix>exp.txt: one line per command: `R <cycles>` for a reset (the SE0 the bus must show) and
    `P <symbols>` for a packet, the symbols it must put on the bus as the digits 2 (J), 1 (K) and 0 (SE0)."""
    items = scriptItems()
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    frames = framesForScript(items)
    for i, words in enumerate(frames):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(buildDataFrame(words)))
    lines = [f"R {resetCycles(value)}\n" if kind == "reset" else f"P {''.join(str(s) for s in expectedSymbols(value))}\n" for kind, value in items]
    Path(f"{prefix}exp.txt").write_text("".join(lines))
    Path(f"{prefix}frames.txt").write_text(f"{len(frames)}\n")
    return len(frames), len(items)


# ---------------------------------------------------------------------------- both engines: UsbHostNrzi.pio and UsbHostRx.pio
class TwoEngineBusModel:
    """UsbHostNrzi.pio, UsbHostRx.pio and the wire to a UsbDevice, as far as the words go: it takes the TX words the host sends to the transmitter (a
    command word and the byte words of its packet, up to the one with the last-byte flag; a reset is a command word alone) and returns the RX words the
    receiver would push: nothing for a packet that expects no answer, otherwise RX_WORDS words of raw symbols, or the one word of all ones when the
    device stays silent."""

    def __init__(self, device):
        self.device = device
        self.command, self.packet = None, []

    def feed(self, words):
        produced = []
        for word in words:
            if self.command is None:
                if word & RESET_COMMAND:
                    self.device.reset()
                else:
                    self.command, self.packet = word, []
                continue
            self.packet.append(word & 0xFF)
            if word & LAST_BYTE:
                produced += self.execute()
        return produced

    def execute(self):
        command, data = self.command, self.packet
        self.command, self.packet = None, []
        if len(data) < 2 or data[0] != bytesOf(SYNC_BITS)[0] or data[1] != pidByte(data[1] & 15):
            raise ValueError("a packet does not start with SYNC and a PID byte")
        try:
            answer = self.device.handle(Packet(data[1] & 15, bytes(data[2:])))
        except UsbError:                                             # a packet the device cannot use: it stays silent
            answer = None
        if not command & ANSWER_EXPECTED:
            return []
        if answer is None:
            return [TIMEOUT_WORD]
        received = symbolsToWords(encode(answer))[:RX_WORDS]
        return received + [0xAAAAAAAA] * (RX_WORDS - len(received))          # idle J after the packet


class TwoEngineRecordingLink(RecordingLink):
    """PioUsb.RecordingLink for the pair: the RX words are those of engine 1, the receiver."""

    def __init__(self, device):
        super().__init__(device)
        self.bus = TwoEngineBusModel(device)

    def readWords(self, count, timeout=1.0, engine=0):
        assert engine == 1, "the words come from the receiver, engine 1"
        return super().readWords(count, timeout)


class TwoEngineUsbHost(UsbHost):
    """PioUsb.UsbHost for UsbHostNrzi.pio (engine 0) and UsbHostRx.pio (engine 1): every packet is a command word and its byte words; when an answer
    is wanted the transmitter wakes the receiver, which always captures RX_WORDS words of raw symbols (or one word of all ones after its time-out)."""

    wordsOf = staticmethod(packetWords)          # a packet to its TX words (CrcUsbHost: the CRC16 of a data packet is computed by the engine)

    def primitive(self, packet, rxWords=0):
        packets = [] if packet is None else packet if isinstance(packet, list) else [packet]
        words = []
        for i, one in enumerate(packets):
            words += self.wordsOf(one, answer=i == len(packets) - 1 and rxWords > 0)
        if words:
            sendWords(self.link, words)
        if not rxWords:
            return None
        first = self.link.readWords(1, 5.0, engine=1)
        if first[0] == TIMEOUT_WORD:
            return None
        return decode(wordsToSymbols(first + self.link.readWords(RX_WORDS - 1, 5.0, engine=1)))

    RESET_RECOVERY_US = 10000            # the device may need up to 10 ms after the end of a reset before it answers (USB 2.0, 7.1.7.5)
    realTime = True                      # wait for the reset on the bus; a script for the simulation does not

    def reset(self):
        """A bus reset: the transmitter holds SE0 for RESET_US, then the host waits for the device to recover. The next command is not queued before that: the
        transmitter would start it the moment the reset is over."""
        sendWords(self.link, [resetWord(self.RESET_US)])
        if self.realTime:
            time.sleep((self.RESET_US + self.RESET_RECOVERY_US) / 1e6)


def loadPair(port):
    """Loads the receiver on engine 1 first (it clears the flag and waits), then the transmitter on engine 0, into the FPGA on `port`."""
    from PicoSupport import loadProgram
    loadProgram("UsbHostRx.pio", port, RX_LOAD_ARGS)
    loadProgram("UsbHostNrzi.pio", port, LOAD_ARGS)


def writeEnumerationScript(prefix):
    """Runs the host against the device model and writes <prefix><n>.hex (the data frames for the transmitter), <prefix>rx.txt (the RX words after each
    frame) and <prefix>exp.txt (every RX word the receiver must return, in order), for the simulation testbench."""
    from UsbDeviceModel import UsbDevice
    link = TwoEngineRecordingLink(UsbDevice())
    host = TwoEngineUsbHost(link)
    host.realTime = False                # the testbench's serial link and the simulated bus take the time
    host.enumerate(polls=3)
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    for i, frame in enumerate(link.frames):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(frame))
    Path(f"{prefix}rx.txt").write_text("".join(f"{n}\n" for n in link.rxPerFrame))
    Path(f"{prefix}exp.txt").write_text("".join(f"{w:08x}\n" for w in link.expected))
    return len(link.frames)


# ---------------------------------------------------------------------------- UsbHostNrziRx.pio: transmit and receive in one engine
MIN_GAP_BITS = 1                         # the program drives at least one idle J bit time before a packet
MAX_GAP_BITS = 16
MAX_RX_WORDS = 15


def oneEngineCommandWord(gapBits, rxWords, timeoutUs):
    """The command word of UsbHostNrziRx.pio."""
    if not MIN_GAP_BITS <= gapBits <= MAX_GAP_BITS:
        raise UsbError(f"{MIN_GAP_BITS} to {MAX_GAP_BITS} idle bit times before a packet, not {gapBits}")
    if not 0 <= rxWords <= MAX_RX_WORDS:
        raise UsbError(f"a command receives at most {MAX_RX_WORDS} words")
    steps = round(timeoutUs * 1e-6 * CLOCK_HZ / 2)
    if not 0 <= steps < 1 << 24:
        raise UsbError("time-out out of range")
    return (gapBits - 1) | (rxWords << 4) | (steps << 8)


def byteWords(packet):
    data = packetBytes(packet)
    return [b | (LAST_BYTE if i == len(data) - 1 else 0) for i, b in enumerate(data)]


class NrziBusModel:
    """UsbHostNrziRx.pio and the wire to a UsbDevice, as far as the words go: it takes the TX words the host sends (a command word and the byte
    words of its packet, up to the one with the last-byte flag) and returns the RX words the program would push."""

    def __init__(self, device):
        self.device = device
        self.command, self.packet = None, []

    def feed(self, words):
        produced = []
        for word in words:
            if self.command is None:
                self.command = ((word >> 4) & 15, word >> 8)         # words to receive, time-out
                self.packet = []
                continue
            self.packet.append(word & 0xFF)
            if word & LAST_BYTE:
                produced += self.execute()
        return produced

    def execute(self):
        (nRx, _timeout), data = self.command, self.packet
        self.command, self.packet = None, []
        if bitsOf(bytes(data[:1])) != SYNC_BITS or len(data) < 2 or data[1] != pidByte(data[1] & 15):
            raise UsbError("a packet does not start with SYNC and a PID byte")
        try:
            answer = self.device.handle(Packet(data[1] & 15, bytes(data[2:])))
        except UsbError:
            answer = None
        if not nRx:
            return []
        if answer is None:
            return [TIMEOUT_WORD]
        received = symbolsToWords(encode(answer))[:nRx]
        return received + [0xAAAAAAAA] * (nRx - len(received))       # idle J after the packet


class NrziRecordingLink(RecordingLink):
    """PioUsb.RecordingLink for UsbHostNrziRx.pio."""

    def __init__(self, device):
        super().__init__(device)
        self.bus = NrziBusModel(device)


class NrziUsbHost(UsbHost):
    """PioUsb.UsbHost for UsbHostNrziRx.pio: every packet is a command word and its byte words; the answer comes back as raw symbols."""

    def primitive(self, packet, rxWords=0):
        packets = [] if packet is None else packet if isinstance(packet, list) else [packet]
        words = []
        for i, one in enumerate(packets):
            last = i == len(packets) - 1
            words += [oneEngineCommandWord(PACKET_GAP if i else MIN_GAP_BITS, rxWords if last else 0, self.ANSWER_TIMEOUT_US)] + byteWords(one)
        if words:
            sendWords(self.link, words)
        if not rxWords:
            return None
        first = self.link.readWords(1, 5.0)
        if first[0] == TIMEOUT_WORD:
            return None
        received = first + (self.link.readWords(rxWords - 1, 5.0) if rxWords > 1 else [])
        return decode(wordsToSymbols(received))

    def reset(self):
        """UsbHostNrziRx.pio has no bus reset (12 ms of SE0): the device must be in its reset state already."""


def writeOneEngineScript(prefix):
    """Runs the host against the device model and writes <prefix><n>.hex (the data frames), <prefix>rx.txt (the RX words after each frame) and
    <prefix>exp.txt (every RX word the engine must return, in order), for the simulation testbench."""
    from UsbDeviceModel import UsbDevice
    link = NrziRecordingLink(UsbDevice())
    NrziUsbHost(link).enumerate(polls=3)
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    for i, frame in enumerate(link.frames):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(frame))
    Path(f"{prefix}rx.txt").write_text("".join(f"{n}\n" for n in link.rxPerFrame))
    Path(f"{prefix}exp.txt").write_text("".join(f"{w:08x}\n" for w in link.expected))
    return len(link.frames)


# ---------------------------------------------------------------------------- UsbHostNrziCrc.pio: the CRC16 of a data packet computed by the engine
# The blocks of the program (absolute addresses, see the header of UsbHostNrziCrc.pio): bits 13:8 of a TX word say where to go when its byte is out.
CRC_CONT, CRC_START, CRC_APPEND, CRC_HI, CRC_LAST = 32, 19, 13, 7, 34
CRC_SHIFT = 8
CRC_LOAD_ARGS = (LOAD_ARGS + " --crcWidth 16 --crcPoly 0xA001 --crcInit 0xFFFF --crcXorOut 0xFFFF --crcResidue 0xB001 --crcReflected --crcFeed out")


def crcPacketWords(packet, answer=False):
    """The command word and the TX words of a packet for UsbHostNrziCrc.pio. A data packet (DATA0 or DATA1 with at least one data byte) goes out without its CRC16: the
    engine feeds the data bytes through its CRC unit and sends the two bytes itself, from two placeholder words. Every other packet goes out as it is."""
    data = packetBytes(packet)
    isData = packet.pid in (PID_DATA0, PID_DATA1) and len(packet.payload) > 2
    if isData:
        data = data[:-2]
        if bytes(data[2:]) and packet.payload[-2:] != crc16Bytes(packet.payload[:-2]):
            raise ValueError("the packet's CRC16 is not the one of its data")
    words = [commandWord(answer)]
    for i, byte in enumerate(data):
        if i == len(data) - 1:
            goto = CRC_APPEND if isData else CRC_LAST
        else:
            goto = CRC_START if isData and i == 1 else CRC_CONT
        words.append(byte | (goto << CRC_SHIFT))
    if isData:
        words += [CRC_HI << CRC_SHIFT, CRC_LAST << CRC_SHIFT]          # placeholders: the low and the high CRC byte are ORed in by the engine
    return words


def crc16Bytes(data):
    from PioUsb import crc16
    return crc16(data).to_bytes(2, "little")


class CrcUsbHost(TwoEngineUsbHost):
    """TwoEngineUsbHost with the CRC16 of every data packet computed in the engine (UsbHostNrziCrc.pio on engine 0, UsbHostRx.pio on engine 1). The program has no bus
    reset, so `reset` does nothing: reset the bus first (resetBus in UsbOnePicoCheck.py)."""

    wordsOf = staticmethod(crcPacketWords)

    def reset(self):
        pass


def writeCrcScript(prefix):
    """<prefix><n>.hex: the data frames of the same packets as `script`, as UsbHostNrziCrc.pio takes them; <prefix>exp.txt: the symbols each must put on the bus
    (`P <symbols>`: the packet with its CRC16, as PioUsb.encode makes it); <prefix>frames.txt: the number of frames. There is no reset in this program."""
    packets = packetsForScript()
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    frames, current = [], []
    for packet in packets:
        words = crcPacketWords(packet)
        if len(current) + len(words) > MAX_DATA_WORDS:
            frames.append(current)
            current = []
        current += words
    frames.append(current)
    for i, words in enumerate(frames):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(buildDataFrame(words)))
    Path(f"{prefix}exp.txt").write_text("".join(f"P {''.join(str(sym) for sym in expectedSymbols(p))}\n" for p in packets))
    Path(f"{prefix}frames.txt").write_text(f"{len(frames)}\n")
    return len(frames), len(packets)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    script = sub.add_parser("script", help="write the frames and the expected symbols of the transmitter's simulation script")
    script.add_argument("--dry-run", metavar="PREFIX", required=True)
    enumerate_ = sub.add_parser("enumerate", help="write the frames and RX words of a whole enumeration on both engines")
    enumerate_.add_argument("--dry-run", metavar="PREFIX", required=True)
    crc = sub.add_parser("script-crc", help="write the frames and the expected symbols of the simulation script of UsbHostNrziCrc.pio (CRC16 computed by the engine)")
    crc.add_argument("--dry-run", metavar="PREFIX", required=True)
    one = sub.add_parser("enumerate-one", help="write the frames and RX words of a whole enumeration on one engine (UsbHostNrziRx.pio)")
    one.add_argument("--dry-run", metavar="PREFIX", required=True)
    for name, text in (("load", "load UsbHostRx.pio on engine 1 and UsbHostNrzi.pio on engine 0"),
                       ("run", "reset the bus, enumerate the device and poll endpoint 1")):
        sub_ = sub.add_parser(name, help=text)
        sub_.add_argument("--port", required=True, help="serial port, e.g. /dev/ttyUSB1")
        sub_.add_argument("--baud", type=int, default=115200)
        if name == "run":
            sub_.add_argument("--polls", type=int, default=4)
    args = parser.parse_args()
    if args.command == "script":
        frames, packets = writeScript(args.dry_run)
        print(f"{packets} packets in {frames} data frame(s)")
    elif args.command == "enumerate":
        print(f"{writeEnumerationScript(args.dry_run)} data frame(s)")
    elif args.command == "script-crc":
        frames, packets = writeCrcScript(args.dry_run)
        print(f"{packets} packets in {frames} data frame(s)")
    elif args.command == "enumerate-one":
        print(f"{writeOneEngineScript(args.dry_run)} data frame(s)")
    elif args.command == "load":
        loadPair(args.port)
        print("loaded UsbHostRx.pio on engine 1 and UsbHostNrzi.pio on engine 0: D+ on pad 1, D- on pad 2")
    else:
        from PioLink import Link, LinkError
        try:
            with Link.open(args.port, args.baud) as link:
                found = TwoEngineUsbHost(link, print).enumerate(polls=args.polls)
        except (LinkError, UsbError) as error:
            sys.exit(f"error: {error}")
        print(f"enumerated: address {found['address']}, {len(found['reports'])} report(s)")


if __name__ == "__main__":
    sys.exit(main())
