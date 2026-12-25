#!/usr/bin/env python3
"""Tests of PioToHex's extensions to the instruction set: xor, crc as a source, set crc (run: python3 Tools/PioToHexExtensionTest.py; needs `make pioHex`).

The expected words are worked out from the instruction format: MOV is 101 | delay/side | dst[7:5] | op[4:3] | src[2:0]; IN is 010 | .. | src[7:5] | count;
SET is 111 | .. | dst[7:5] | value. The extensions use the free codes: MOV operation 11 (xor), MOV and IN source 100 (crc), SET destination 101 (crc)."""

import subprocess
import tempfile
import unittest
from pathlib import Path

repo = Path(__file__).resolve().parent.parent
tool = repo / "Tools" / "PioToHex" / "target" / "release" / "PioToHex"


def assemble(body):
    """The words of `body` as one program; raises RuntimeError with the tool's message."""
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "p.pio"
        src.write_text(".program p\n" + body)
        result = subprocess.run([str(tool), str(src), str(Path(tmp) / "p")], capture_output=True, text=True)
        if result.returncode:
            raise RuntimeError(result.stderr.strip())
        return [int(w, 16) for w in (Path(tmp) / "p.hex").read_text().split()]


@unittest.skipUnless(tool.exists(), "PioToHex is not built (make pioHex)")
class ExtensionTest(unittest.TestCase):
    def one(self, line):
        return assemble(line + "\n")[0]

    def testXor(self):
        self.assertEqual(self.one("xor x, y"), 0xA03A)
        self.assertEqual(self.one("xor y, x"), 0xA059)
        self.assertEqual(self.one("xor isr, osr"), 0xA0DF)
        self.assertEqual(self.one("xor osr, null"), 0xA0FB)
        self.assertEqual(self.one("xor x, status"), 0xA03D)

    def testTheDelayIsKept(self):
        self.assertEqual(self.one("xor osr, x [5]"), 0xA5F9)

    def testCrcAsASource(self):
        self.assertEqual(self.one("mov x, crc"), 0xA024)
        self.assertEqual(self.one("mov osr, crc"), 0xA0E4)
        self.assertEqual(self.one("mov x, ~crc"), 0xA02C)
        self.assertEqual(self.one("mov y, ::crc"), 0xA054)
        self.assertEqual(self.one("xor x, crc"), 0xA03C)

    def testInFromCrc(self):
        self.assertEqual(self.one("in crc, 16"), 0x4090)
        self.assertEqual(self.one("in crc, 32"), 0x4080)

    def testSetCrc(self):
        self.assertEqual(self.one("set crc, 3"), 0xE0A3)
        self.assertEqual(self.one("set crc, 0"), 0xE0A0)

    def testStandardInstructionsAreUntouched(self):
        self.assertEqual(self.one("mov x, status"), 0xA025)
        self.assertEqual(self.one("mov x, y"), 0xA022)
        self.assertEqual(self.one("set pindirs, 3"), 0xE083)
        self.assertEqual(self.one("in null, 8"), 0x4068)
        self.assertEqual(self.one("mov x, ~y"), 0xA02A)

    def testLabelsAndCommentsAndTheIndexAreKept(self):
        words = assemble("    set x, 1\ntop:\n    xor x, y     ; x ^= y\n    mov x, crc // read it\n    jmp x-- top\n")
        self.assertEqual(words, [0xE021, 0xA03A, 0xA024, 0x0041])          # the jump goes back to 1: the extensions did not move it

    def testSideSetIsKept(self):
        plain = assemble(".side_set 1 opt\n    set pindirs, 1 side 1\n")[0]
        crc = assemble(".side_set 1 opt\n    set crc, 1 side 1\n")[0]
        self.assertEqual(crc, plain | 0x20)

    def testAPatchStaysInItsProgram(self):
        source = ".program a\n    mov x, y\n.program b\n    xor x, y\n"
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "p.pio"
            src.write_text(source)
            for name, word in (("a", 0xA022), ("b", 0xA03A)):
                subprocess.run([str(tool), str(src), str(Path(tmp) / name), name], check=True)
                self.assertEqual(int((Path(tmp) / f"{name}.hex").read_text(), 16), word, name)

    def testErrors(self):
        for body, message in (("xor pins, x\n", "xor takes"), ("xor x\n", "xor needs a source"), ("xor 5, x\n", "xor takes")):
            with self.assertRaisesRegex(RuntimeError, message):
                assemble(body)


if __name__ == "__main__":
    unittest.main()
