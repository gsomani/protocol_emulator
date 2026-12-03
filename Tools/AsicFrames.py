#!/usr/bin/env python3
"""Writes the frames that the ASIC testbench (Fpga/Sim/PioAsicTb.cpp) sends, as hex text, one byte per line.

  AsicFrames.py <outDir>      AsicBlink.hex, AsicBlinkBad.hex (bad checksum), AsicPin.hex, AsicData4.hex, AsicData5.hex

Blink: `set pins 1; set pins 0` wrapped, pin 0 toggles. Pin: `jmp pin 2; set pins 1; set pins 0` with the jump pin 1, so pin 0
stays low while pin 1 is high. The data frames hold 4 and 5 words: the ASIC loader takes at most 4.
"""

import sys
from pathlib import Path

from PioFrame import LoadConfig, ProgramMeta, buildDataFrame, buildFrame, frameToHex


def main(outDir):
    out = Path(outDir)
    out.mkdir(parents=True, exist_ok=True)
    blink = buildFrame(ProgramMeta(words=[0xE001, 0xE000], wrapBottom=0, wrapTop=1), LoadConfig(setCount=1, pinsDirInit=1))
    bad = bytearray(blink)
    bad[-1] ^= 0x55
    pin = buildFrame(ProgramMeta(words=[0x00C2, 0xE001, 0xE000], wrapBottom=0, wrapTop=2), LoadConfig(setCount=1, pinsDirInit=1, jmpPin=1))
    frames = {"AsicBlink": blink, "AsicBlinkBad": bytes(bad), "AsicPin": pin,
              "AsicData4": buildDataFrame([1, 2, 3, 4]), "AsicData5": buildDataFrame([1, 2, 3, 4, 5])}
    for name, frame in frames.items():
        (out / (name + ".hex")).write_text(frameToHex(frame))


if __name__ == "__main__":
    main(sys.argv[1])
