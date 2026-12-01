#!/usr/bin/env python3
"""Packets for the transmit-only USB low-speed program with NRZI and bit stuffing in the PIO program (UsbHostNrzi.pio).

  PioUsbNrzi.py script --dry-run Build/Frames/UsbNrzi_     write the frames and the expected bus symbols of the simulation script (UsbHostNrzi.pio)
  PioUsbNrzi.py enumerate --dry-run Build/Frames/UsbNrziRx_ write the frames and the expected RX words of a whole enumeration (UsbHostNrziRx.pio)

UsbHost.pio takes line symbols, so PioUsb.py does the NRZI coding and the bit stuffing; here the host sends the bits of the packet
as they are, one byte to a TX word, and the program does both. What stays on this side is SYNC, the PID byte and its check nibble,
the CRC5 and CRC16 (the same functions as PioUsb.py) and the framing of the words:

  command word: the idle J bit times before the packet, minus 1
  byte word:    bits 7:0 = the byte, least significant bit first on the wire; bit 8 = 1 on the last byte of the packet

The expected waveform of a packet is PioUsb.encode(packet): the program has to put exactly those symbols on the bus, each 18 clocks long.

UsbHostNrziRx.pio is the same transmitter with the receiver of UsbHost.pio in the same engine (42 words, relative jumps). Its command word
comes first, as in UsbHost.pio: 3:0 = idle bit times before the packet - 1, 7:4 = words to receive, 31:8 = the time-out in steps of 2 cycles;
what it receives is raw symbols, so decoding (and the CRC) stays on this side. NrziUsbHost is PioUsb.UsbHost with its primitive rebuilt for
that program, so the whole enumeration of PioUsb.py runs on it; NrziBusModel says what the program does with the words, so a script of
a whole enumeration can be written without the board.
"""

import argparse
import random
import sys
from pathlib import Path

from PioFrame import MAX_DATA_WORDS, buildDataFrame, frameToHex
from PioUsb import (CLOCK_HZ, PACKET_GAP, PID_ACK, PID_DATA0, PID_DATA1, PID_IN, PID_SETUP, SYNC_BITS, TIMEOUT_WORD, Packet,
                    RecordingLink, UsbError, UsbHost, bitsOf, bytesOf, dataPacket, decode, encode, handshake, pidByte, sendWords,
                    symbolsToWords, tokenPacket, wordsToSymbols)

# the settings of the load frame (UsbHostNrzi.pio): D+ is pad 1, D- pad 2; idle J on the output register, pins released
LOAD_ARGS = ("--clkDiv 1 --inBase 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 "
             "--inShift right --outShift right --autoPull 8 --pinsOutInit 0x4 --pinsDirInit 0x0")
LAST_BYTE = 1 << 8
MIN_GAP_BITS = 1                         # the program drives at least one idle J bit time before a packet


def packetBytes(packet):
    """SYNC, the PID byte (PID and its complement) and the payload, as the bytes the program sends."""
    return [bytesOf(SYNC_BITS)[0], pidByte(packet.pid)] + list(packet.payload)


def packetWords(packet, gapBits=MIN_GAP_BITS):
    """The command word and one TX word per byte, for one packet."""
    if gapBits < MIN_GAP_BITS:
        raise ValueError(f"at least {MIN_GAP_BITS} idle bit time(s) before a packet")
    data = packetBytes(packet)
    return [gapBits - 1] + [b | (LAST_BYTE if i == len(data) - 1 else 0) for i, b in enumerate(data)]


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
    stuffed 0 as the last bit), with different idle times."""
    rnd = random.Random(seed)
    packets = [(tokenPacket(PID_IN, 0, 0), 3), (tokenPacket(PID_SETUP, 5, 1), 4), (tokenPacket(PID_IN, 0x7F, 0xF), 1),
               (dataPacket(PID_DATA1, b""), 2), (handshake(PID_ACK), 1),
               (dataPacket(PID_DATA0, bytes([0xFF] * 8)), 2), (dataPacket(PID_DATA1, bytes([0x7F, 0xFE, 0x3F, 0xFC, 0x1F, 0xF8, 0x0F, 0xF0])), 1),
               (dataPacket(PID_DATA0, bytes([0x00] * 8)), 5)]
    packets += [(dataPacket(PID_DATA0 if i % 2 == 0 else PID_DATA1, bytes(rnd.randrange(256) for _ in range(rnd.randrange(1, 9)))), 1 + i % 4)
                for i in range(12)]
    # packets whose last bit is a stuffed 0: found by trying
    found = 0
    while found < 3:
        candidate = dataPacket(PID_DATA0, bytes(rnd.randrange(256) for _ in range(rnd.randrange(0, 9))))
        if trailingStuff(candidate):
            packets.append((candidate, 1 + found))
            found += 1
    return packets


def framesForScript(packets, maxWords=MAX_DATA_WORDS):
    """The packets' words in as few data frames as the frame size allows, a packet never split."""
    frames, current = [], []
    for packet, gap in packets:
        words = packetWords(packet, gap)
        if len(current) + len(words) > maxWords:
            frames.append(current)
            current = []
        current += words
    frames.append(current)
    return frames


def writeScript(prefix):
    """<prefix><n>.hex: the data frames; <prefix>exp.txt: one line per packet, the idle bit times before it and the symbols it
    must put on the bus as the digits 2 (J), 1 (K) and 0 (SE0)."""
    packets = packetsForScript()
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    frames = framesForScript(packets)
    for i, words in enumerate(frames):
        Path(f"{prefix}{i}.hex").write_text(frameToHex(buildDataFrame(words)))
    lines = [f"{gap} {''.join(str(s) for s in expectedSymbols(packet))}\n" for packet, gap in packets]
    Path(f"{prefix}exp.txt").write_text("".join(lines))
    Path(f"{prefix}frames.txt").write_text(f"{len(frames)}\n")
    return len(frames), len(packets)


# ---------------------------------------------------------------------------- UsbHostNrziRx.pio: transmit and receive in one engine
MAX_GAP_BITS = 16
MAX_RX_WORDS = 15


def commandWord(gapBits, rxWords, timeoutUs):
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
            words += [commandWord(PACKET_GAP if i else MIN_GAP_BITS, rxWords if last else 0, self.ANSWER_TIMEOUT_US)] + byteWords(one)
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


def writeEnumerationScript(prefix):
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


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    script = sub.add_parser("script", help="write the frames and the expected symbols of the simulation script (UsbHostNrzi.pio)")
    script.add_argument("--dry-run", metavar="PREFIX", required=True)
    enumerate_ = sub.add_parser("enumerate", help="write the frames and RX words of a whole enumeration (UsbHostNrziRx.pio)")
    enumerate_.add_argument("--dry-run", metavar="PREFIX", required=True)
    args = parser.parse_args()
    if args.command == "script":
        frames, packets = writeScript(args.dry_run)
        print(f"{packets} packets in {frames} data frame(s)")
    else:
        print(f"{writeEnumerationScript(args.dry_run)} data frame(s)")


if __name__ == "__main__":
    sys.exit(main())
