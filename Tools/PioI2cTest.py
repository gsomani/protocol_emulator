#!/usr/bin/env python3
"""Unit tests for PioI2c.py with a fake link (run: python3 Tools/PioI2cTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import I2cTransaction as i2c
from PioLink import LinkError


class FakeLink:
    """Records data frames, answers with scripted acknowledgement statuses and RX words."""

    def __init__(self, statuses=(), rx=()):
        self.statuses, self.rx, self.sent = list(statuses), list(rx), []

    def send(self, frame):
        self.sent.append(frame)

    def expectAck(self, timeout=1.0):
        return self.statuses.pop(0) if self.statuses else 0

    def expectOk(self, what, timeout=1.0):
        raise LinkError(f"{what} refused")

    def readWords(self, count, timeout=1.0):
        if len(self.rx) < count:
            raise LinkError(f"timeout: got {len(self.rx)} of {count} word(s) from the engine")
        out, self.rx = self.rx[:count], self.rx[count:]
        return out


def words16(words):
    """The 16-bit records of a word list (all words are left-justified)."""
    assert all(w & 0xFFFF == 0 for w in words)
    return [w >> 16 for w in words]


class EncodingTest(unittest.TestCase):
    def testStartStopRepStart(self):
        # the Pico SDK's pio_i2c_start / stop / repstart sequences
        self.assertEqual(words16(i2c.startWords()), [0x0400, 0xFF80, 0xF780])
        self.assertEqual(words16(i2c.stopWords()), [0x0800, 0xF780, 0xFF80, 0xFF81])
        self.assertEqual(words16(i2c.repStartWords()), [0x0C00, 0xF781, 0xFF81, 0xFF80, 0xF780])

    def testAddressAndData(self):
        self.assertEqual(i2c.addressWord(0x50, False) >> 16, (0x50 << 2) | 1)     # SDK: addr << 2 | 1
        self.assertEqual(i2c.addressWord(0x50, True) >> 16, (0x50 << 2) | 3)      # SDK: addr << 2 | 3
        self.assertEqual(i2c.writeByteWord(0x12, False) >> 16, (0x12 << 1) | 1)
        self.assertEqual(i2c.writeByteWord(0x12, True) >> 16, (0x12 << 1) | 0x200 | 1)
        self.assertEqual(i2c.readByteWord(False) >> 16, 0x1FE)
        self.assertEqual(i2c.readByteWord(True) >> 16, 0x1FE | 0x200 | 1)

    def testAddressRange(self):
        with self.assertRaises(ValueError):
            i2c.writeTransaction(0x80, b"\x00")

    def testTransactionShapes(self):
        t = i2c.writeTransaction(0x50, bytes([0x10, 0xAB, 0xCD]))
        self.assertEqual((len(t.words), t.rxCount, t.reads), (11, 4, []))
        self.assertEqual(t.sent, [0xA0, 0x10, 0xAB, 0xCD])
        t = i2c.writeReadTransaction(0x50, b"\x10", 3)
        self.assertEqual((len(t.words), t.rxCount, t.reads), (18, 6, [3, 4, 5]))
        self.assertEqual(t.sent[:3], [0xA0, 0x10, 0xA1])
        t = i2c.writeTransaction(0x50, b"\x01", stop=False)
        self.assertEqual(len(t.words), 5)
        t = i2c.probeTransaction(0x52)
        self.assertEqual((len(t.words), t.rxCount), (8, 1))

    def testChunks(self):
        self.assertEqual([len(c) for c in i2c.chunks(list(range(18)))], [8, 8, 2])
        self.assertEqual(i2c.chunks([]), [])


class RunTest(unittest.TestCase):
    def testWriteEchoesChecked(self):
        t = i2c.writeTransaction(0x50, bytes([0x10, 0xAB]))
        link = FakeLink(rx=[0xA0, 0x10, 0xAB])
        self.assertEqual(i2c.run(link, t), b"")
        self.assertEqual(len(link.sent), 2)          # 9 words: two frames

    def testReadReturnsTheSlaveBytes(self):
        t = i2c.writeReadTransaction(0x50, b"\x10", 2)
        link = FakeLink(rx=[0xA0, 0x10, 0xA1, 0x55, 0x66])
        self.assertEqual(i2c.run(link, t), bytes([0x55, 0x66]))

    def testBusErrorOnWrongEcho(self):
        t = i2c.writeTransaction(0x50, b"\x10")
        with self.assertRaisesRegex(i2c.I2cError, "bus error: sent a0 but SDA read a1"):
            i2c.run(FakeLink(rx=[0xA1, 0x10]), t)

    def testMissingWordsMeansNoAcknowledge(self):
        t = i2c.probeTransaction(0x52)
        with self.assertRaisesRegex(i2c.I2cError, "no acknowledge"):
            i2c.run(FakeLink(rx=[]), t)

    def testProbe(self):
        self.assertTrue(i2c.runProbe(FakeLink(rx=[0xA0]), 0x50))
        self.assertFalse(i2c.runProbe(FakeLink(rx=[]), 0x52))

    def testFullFifoIsRetried(self):
        link = FakeLink(statuses=[6, 6, 0], rx=[0xA0])
        i2c.sendWords(link, i2c.probeTransaction(0x50).words, pause=0)
        self.assertEqual(len(link.sent), 3)           # the same frame, three times
        self.assertEqual(link.sent[0], link.sent[2])

    def testStuckFifoGivesUp(self):
        link = FakeLink(statuses=[6] * 100)
        with self.assertRaisesRegex(LinkError, "stayed full"):
            i2c.sendWords(link, [0], retries=5, pause=0)


if __name__ == "__main__":
    unittest.main()
