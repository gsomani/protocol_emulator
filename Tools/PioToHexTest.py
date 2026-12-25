#!/usr/bin/env python3
"""Tests of PioToHex's relative-jump mode (run: python3 Tools/PioToHexTest.py; needs the assembler built: `make pioHex`).

The relative words are compared with the absolute words of the same program: an absolute JMP word with its address field replaced by the
distance to it (mod 32) must be the relative word, and nothing else may change."""

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

repo = Path(__file__).resolve().parent.parent
tool = repo / "Tools" / "PioToHex" / "target" / "release" / "PioToHex"


def assemble(source, *flags, name="p"):
    """Runs PioToHex on `source`; returns (words, info) or raises RuntimeError with the tool's message."""
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / f"{name}.pio"
        src.write_text(source)
        result = subprocess.run([str(tool), *flags, str(src), str(Path(tmp) / name)], capture_output=True, text=True)
        if result.returncode:
            raise RuntimeError(result.stderr.strip())
        words = [int(w, 16) for w in (Path(tmp) / f"{name}.hex").read_text().split()]
        return words, json.loads((Path(tmp) / f"{name}.json").read_text())


def program(body, pragma=False):
    return ("; PioToHex: relative\n" if pragma else "") + ".program p\n" + body


SMALL = """
top:
    nop
    set x, 3
loop:
    jmp x-- loop [2]
    jmp !x skip
    jmp pin top
    jmp y-- top
skip:
    jmp x!=y, back
    nop
back:
    jmp !osre top
    jmp top
    jmp skip
"""


@unittest.skipUnless(tool.exists(), "PioToHex is not built (make pioHex)")
class RelativeTest(unittest.TestCase):
    def testEachProgramKeepsItsLabels(self):
        source = ".program a\n    nop\ntop:\n    jmp top\n.program b\ntop:\n    jmp top\n"
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "p.pio"
            src.write_text(source)
            for name, words in (("a", ["a042", "0000"]), ("b", ["0000"])):
                subprocess.run([str(tool), "--relative", str(src), str(Path(tmp) / name), name], check=True)
                self.assertEqual((Path(tmp) / f"{name}.hex").read_text().split(), words, name)

    def testTheRelativeWordIsTheAbsoluteWordWithTheDistance(self):
        absolute, info = assemble(program(SMALL))
        relative, rinfo = assemble(program(SMALL), "--relative")
        self.assertFalse(info["relativeJumps"])
        self.assertTrue(rinfo["relativeJumps"])
        self.assertEqual(len(absolute), len(relative))
        jumps = 0
        for addr, (a, r) in enumerate(zip(absolute, relative)):
            if a >> 13 == 0:                                     # JMP
                jumps += 1
                self.assertEqual(r, (a & ~0x1F) | (((a & 0x1F) - addr) & 0x1F), f"jump at {addr}")
            else:
                self.assertEqual(a, r, f"word {addr} is not a jump and must not change")
        self.assertEqual(jumps, 8)

    def testThePragmaIsTheFlag(self):
        self.assertEqual(assemble(program(SMALL, pragma=True)), assemble(program(SMALL), "--relative"))

    def testALongProgramWithNearJumps(self):
        body = "".join(f"blk{i}:\n    nop\n    jmp x-- blk{i}\n" for i in range(20)) + "done:\n    jmp done\n"      # 41 words, every jump local
        words, info = assemble(program(body), "--relative")
        self.assertEqual((len(words), info["words"]), (41, 41))
        for i in range(20):
            self.assertEqual(words[2 * i + 1] & 0x1F, (-1) & 0x1F, f"the loop of block {i}")        # one word back, also above address 31
        self.assertEqual(words[40] & 0x1F, 0)                                                         # a jump to itself

    def testWrapPointsAboveThirtyOne(self):
        body = "    nop\n" * 34 + ".wrap_target\ninner:\n    nop\n    jmp x-- inner\n.wrap\n"
        words, info = assemble(program(body), "--relative")
        self.assertEqual((info["wrapBottom"], info["wrapTop"]), (34, 35))

    def testAnAbsoluteProgramOver32WordsIsRefused(self):
        with self.assertRaisesRegex(RuntimeError, "needs relative jumps"):
            assemble(program("    nop\n" * 40))

    def testAJumpOutOfReachIsRefusedWithItsDistance(self):
        body = "top:\n" + "    nop\n" * 20 + "    jmp top\n"                       # 20 words back
        with self.assertRaisesRegex(RuntimeError, r"`top` is -20 words away"):
            assemble(program(body), "--relative")
        body = "    jmp end\n" + "    nop\n" * 17 + "end:\n    nop\n"                # 18 words ahead
        with self.assertRaisesRegex(RuntimeError, r"\+18 words away"):
            assemble(program(body), "--relative")

    def testTheLongestJumpsAreAccepted(self):
        words, _ = assemble(program("top:\n    jmp end\n" + "    nop\n" * 14 + "end:\n    jmp top\n"), "--relative")       # +15 and -15
        self.assertEqual(words[0] & 0x1F, 15)
        self.assertEqual(words[15] & 0x1F, (-15) & 0x1F)
        words, _ = assemble(program("top:\n" + "    nop\n" * 16 + "    jmp top\n"), "--relative")                            # -16
        self.assertEqual(words[16] & 0x1F, 16)

    def testAJumpToANumberIsRefused(self):
        with self.assertRaisesRegex(RuntimeError, "must name a label"):
            assemble(program("    nop\n    jmp 0\n"), "--relative")

    def testDelaysSideSetAndCommentsSurvive(self):
        source = """.program p
.side_set 1 opt
top:
    nop side 1
    jmp x-- top side 0 [3] ; loop
    jmp !y, top [2]        // again
"""
        absolute, _ = assemble(source)
        relative, _ = assemble(source, "--relative")
        self.assertEqual(absolute[0], relative[0])
        for addr in (1, 2):
            self.assertEqual(relative[addr] & ~0x1F, absolute[addr] & ~0x1F, "condition, delay and side-set bits")
            self.assertEqual(relative[addr] & 0x1F, (0 - addr) & 0x1F)


if __name__ == "__main__":
    unittest.main()
