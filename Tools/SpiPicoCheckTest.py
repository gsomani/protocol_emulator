#!/usr/bin/env python3
"""Unit tests for the checks in SpiPicoCheck.py (run: python3 Tools/SpiPicoCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from SpiPicoCheck import checkMosi, firstCounterBreak, parsePicoLine


class CheckTest(unittest.TestCase):
    def testParse(self):
        line = "SpiSlaveCounter: rx=300 last=000102030405060708090a0b0c0d0e0f tx=a4"
        self.assertEqual(parsePicoLine("noise " + line), (300, bytes(range(16)), 0xA4))
        self.assertIsNone(parsePicoLine("SpiSlaveCounter: SPI0 slave, mode 1"))
        self.assertIsNone(parsePicoLine("SpiSlaveCounter: rx=3 last=00 tx=00"))

    def testCounter(self):
        chunk = bytes([0x00]) + bytes(range(0x80, 0x87))                          # 00 80 ... 86
        self.assertIsNone(firstCounterBreak(chunk * 3))                            # restarts every 8
        self.assertIsNone(firstCounterBreak(chunk[:3]))                            # a short last chunk
        self.assertEqual(firstCounterBreak(bytes([0x00, 0x80, 0x82])), 2)          # a missing byte
        self.assertEqual(firstCounterBreak(bytes([0x00, 0x80, 0x80])), 2)          # a repeated byte
        self.assertEqual(firstCounterBreak(bytes([0x80, 0x81])), 0)                # no leading 00
        self.assertEqual(firstCounterBreak(chunk + bytes([0x87])), 8)              # no restart after a chunk
        self.assertEqual(firstCounterBreak(bytes([0x04, 0x0C, 0x14])), 0)          # 3 bits out of step

    def testMosi(self):
        sent = bytes(range(40))
        last = sent[-16:]
        self.assertEqual(checkMosi(sent, 100, 140, last), [])
        self.assertEqual(len(checkMosi(sent, 100, 139, last)), 1)                  # a byte lost
        self.assertEqual(len(checkMosi(sent, 100, 140, bytes(16))), 1)             # wrong data
        self.assertEqual(len(checkMosi(sent, 100, 141, bytes(16))), 2)

    def testShortTransferComparesOnlyWhatWasSent(self):
        sent = b"\xA5\x3C\x00"
        window = bytes(13) + sent
        self.assertEqual(checkMosi(sent, 0, 3, window), [])
        self.assertEqual(len(checkMosi(sent, 0, 3, bytes(13) + b"\xA5\x3C\x01")), 1)


if __name__ == "__main__":
    unittest.main()
