#!/usr/bin/env python3
"""Writes the frames that the ASIC testbench (Fpga/Sim/PioAsicTb.cpp) sends, as hex text, one byte per line.

  AsicFrames.py <outDir>      AsicBlink.hex, AsicBlinkBad.hex (bad checksum), AsicPin.hex, AsicDataFull.hex, AsicDataLong.hex

Blink: `set pins 1; set pins 0` wrapped, pin 0 toggles. Pin: `jmp pin 2; set pins 1; set pins 0` with the jump pin 1, so pin 0
stays low while pin 1 is high. The data frames hold MAX_FRAME_WORDS words and one more: the ASIC loader takes at most MAX_FRAME_WORDS (src/PioAsicTop.sv,
read by PioFrame.py).
"""

import sys
from pathlib import Path

from PioFrame import MAGIC, MAX_DATA_WORDS, TYPE_DATA, LoadConfig, ProgramMeta, buildDataFrame, buildFrame, frameToHex


ASIC_FRAME_WORDS = MAX_DATA_WORDS


def tooLong(words):
    """A data frame of more words than any loader takes (buildDataFrame refuses to build one): the refusal is what is tested."""
    body = bytes([TYPE_DATA, len(words)]) + b"".join(w.to_bytes(4, "little") for w in words)
    return MAGIC + body + bytes([(-sum(body)) & 0xFF])


def main(outDir):
    out = Path(outDir)
    out.mkdir(parents=True, exist_ok=True)
    blink = buildFrame(ProgramMeta(words=[0xE001, 0xE000], wrapBottom=0, wrapTop=1), LoadConfig(setCount=1, pinsDirInit=1))
    bad = bytearray(blink)
    bad[-1] ^= 0x55
    pin = buildFrame(ProgramMeta(words=[0x00C2, 0xE001, 0xE000], wrapBottom=0, wrapTop=2), LoadConfig(setCount=1, pinsDirInit=1, jmpPin=1))
    frames = {"AsicBlink": blink, "AsicBlinkBad": bytes(bad), "AsicPin": pin,
              "AsicDataFull": buildDataFrame(list(range(1, ASIC_FRAME_WORDS + 1))),
              "AsicDataLong": tooLong(list(range(1, ASIC_FRAME_WORDS + 2)))}
    for name, frame in frames.items():
        (out / (name + ".hex")).write_text(frameToHex(frame))


if __name__ == "__main__":
    main(sys.argv[1])
