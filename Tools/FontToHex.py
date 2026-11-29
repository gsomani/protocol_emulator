#!/usr/bin/env python3
"""Convert a PSF1/PSF2 console font (optionally .gz) into a Verilog $readmemh file.

Writes the first 128 glyphs, 16 bytes each (one byte per pixel row, bit 7 = leftmost
pixel), one hex byte per line: 128 * 16 = 2048 lines. Only 8x16 fonts are accepted.

    python3 Tools/FontToHex.py /usr/lib/kbd/consolefonts/default8x16.psfu.gz Fpga/Hdmi/Font8x16.hex
"""
import gzip
import struct
import sys

GLYPHS = 128
HEIGHT = 16


def loadFont(path):
    with open(path, "rb") as fontFile:
        raw = fontFile.read()
    if raw[:2] == b"\x1f\x8b":
        raw = gzip.decompress(raw)
    if raw[:2] == b"\x36\x04":                    # PSF1
        mode, charSize = raw[2], raw[3]
        count = 512 if mode & 1 else 256
        return raw[4:], count, charSize, 8
    if raw[:4] == b"\x72\xb5\x4a\x86":            # PSF2
        (_, headerSize, _, count, charSize, height, width) = struct.unpack("<7I", raw[4:32])
        return raw[headerSize:], count, charSize, width, height
    raise SystemExit("not a PSF1/PSF2 font")


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    info = loadFont(sys.argv[1])
    data, _, charSize, width = info[:4]
    height = info[4] if len(info) > 4 else charSize
    if width != 8 or height != HEIGHT:
        raise SystemExit(f"need an 8x16 font, got {width}x{height}")
    with open(sys.argv[2], "w") as out:
        for ch in range(GLYPHS):
            out.writelines(f"{row:02x}\n" for row in data[ch * charSize:ch * charSize + HEIGHT])


main()
