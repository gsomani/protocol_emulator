#!/usr/bin/env python3
"""Unit tests for CrcHwCheck.py (run: python3 Tools/CrcHwCheckTest.py). The programs themselves are run by PioCrcHwTb in simulation and by `CrcHwCheck.py run` on the board."""

import sys
import tempfile
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import CrcHwCheck as c
import PioCrcModel as m

BY_NAME = {s.name: s for s in c.SCENARIOS}


def answer(scenario, data):
    for words, expected in c.commands(scenario):
        if words[1:] == ([(b << 24) for b in data] if scenario.msbFirst else list(data)):
            return expected
    raise AssertionError("message not in the scenario")


class ExpectedValuesTest(unittest.TestCase):
    def testTheCatalogueCheckValues(self):
        self.assertEqual(answer(BY_NAME["CRC-16/USB"], b"123456789"), [0xB4C8, 0])
        self.assertEqual(answer(BY_NAME["CRC-32"], b"123456789"), [0xCBF43926, 0])
        self.assertEqual(answer(BY_NAME["CRC-16/XMODEM (MSB first)"], b"123456789"), [0x31C30000, 0])      # MSB first: read left-aligned
        self.assertEqual(answer(BY_NAME["CRC-5/USB over bytes"], b"123456789")[0], m.checksum(m.CRC5_USB, b"123456789"))

    def testRandomMessagesAgainstZlib(self):
        for words, expected in c.commands(BY_NAME["CRC-32"]):
            data = bytes(words[1:])
            if len(data) == len(words) - 1 and data:
                self.assertEqual(expected[0], zlib.crc32(data))

    def testAMessageEndingInItsCrcLeavesTheResidue(self):
        for name in ("CRC-16/USB", "CRC-32", "CRC-16/XMODEM (MSB first)"):
            scenario = BY_NAME[name]
            good = [expected[1] for _, expected in c.commands(scenario)]
            self.assertEqual(good.count(0xFFFFFFFF), c.MESSAGES + 1, name)             # the appended ones: half of the messages
            self.assertEqual(good.count(0), c.MESSAGES + 1, name)

    def testTheXorProbe(self):
        for words, expected in c.commands(BY_NAME["XOR"]):
            self.assertEqual(expected, [words[0] ^ words[1]])


class MessageTest(unittest.TestCase):
    def testWordsAreTheCountMinusOneThenOneWordAByte(self):
        words, _ = c.commands(BY_NAME["CRC-16/USB"])[0]
        self.assertEqual(words, [8] + list(b"123456789"))

    def testAnMsbFirstByteIsInTheHighBitsOfItsWord(self):
        words, _ = c.commands(BY_NAME["CRC-16/XMODEM (MSB first)"])[0]
        self.assertEqual(words, [8] + [b << 24 for b in b"123456789"])

    def testNoMessageIsTooLongForAFrame(self):
        for scenario in c.SCENARIOS:
            for words, _ in c.commands(scenario):
                self.assertLessEqual(len(words), 64)

    def testTheLoadArguments(self):
        args = BY_NAME["CRC-16/USB"].loadArgs
        for part in ("--crcWidth 16", "--crcPoly 0xa001", "--crcInit 0xffff", "--crcXorOut 0xffff", "--crcResidue 0xb001", "--crcReflected", "--crcFeed out", "--statusSel 2"):
            self.assertIn(part, args)
        self.assertNotIn("--outShift left", args)
        self.assertIn("--outShift left", BY_NAME["CRC-16/XMODEM (MSB first)"].loadArgs)
        self.assertNotIn("--crcReflected", BY_NAME["CRC-16/XMODEM (MSB first)"].loadArgs)


class ScriptTest(unittest.TestCase):
    def testTheScriptHasAFramePerCommandAndTheirAnswers(self):
        with tempfile.TemporaryDirectory() as tmp:
            entries, words = c.writeScript(str(Path(tmp) / "CrcHw_"))
            manifest = (Path(tmp) / "CrcHw_manifest.txt").read_text().split("\n")[:-1]
            self.assertEqual(len(manifest), entries)
            self.assertEqual(sum(1 for line in manifest if line.startswith("L ")), len(c.SCENARIOS))
            self.assertEqual(sum(int(line.split()[2]) for line in manifest if line.startswith("D ")), words)
            self.assertEqual(len((Path(tmp) / "CrcHw_exp.txt").read_text().split()), words)


if __name__ == "__main__":
    unittest.main()
