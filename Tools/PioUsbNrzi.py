#!/usr/bin/env python3
"""Packets for the transmit-only USB low-speed program with NRZI and bit stuffing in the PIO program (UsbHostNrzi.pio).

  PioUsbNrzi.py script --dry-run Build/Frames/UsbNrzi_     write the frames and the expected bus symbols of the simulation script

UsbHost.pio takes line symbols, so PioUsb.py does the NRZI coding and the bit stuffing; here the host sends the bits of the packet
as they are, one byte to a TX word, and the program does both. What stays on this side is SYNC, the PID byte and its check nibble,
the CRC5 and CRC16 (the same functions as PioUsb.py) and the framing of the words:

  command word: the idle J bit times before the packet, minus 1
  byte word:    bits 7:0 = the byte, least significant bit first on the wire; bit 8 = 1 on the last byte of the packet

The expected waveform of a packet is PioUsb.encode(packet): the program has to put exactly those symbols on the bus, each 18 clocks long.
"""

import argparse
import random
import sys
from pathlib import Path

from PioFrame import MAX_DATA_WORDS, buildDataFrame, frameToHex
from PioUsb import (PID_ACK, PID_DATA0, PID_DATA1, PID_IN, PID_SETUP, SYNC_BITS, bitsOf, bytesOf, dataPacket, encode,
                    handshake, pidByte, tokenPacket)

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


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    script = sub.add_parser("script", help="write the frames and the expected symbols of the simulation script")
    script.add_argument("prefix", nargs="?")
    script.add_argument("--dry-run", metavar="PREFIX", required=True)
    args = parser.parse_args()
    frames, packets = writeScript(args.dry_run)
    print(f"{packets} packets in {frames} data frame(s)")


if __name__ == "__main__":
    sys.exit(main())
