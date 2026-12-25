#!/usr/bin/env python3
"""Unit tests for PioI2c.py with a fake link (run: python3 Tools/PioI2cTest.py)."""

import random
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import I2cTransaction as i2c
from PioI2c import loadArgs
from PioLink import LinkError


class LoadArgsTest(unittest.TestCase):
    def testPadZeroIsTheSimulationSetting(self):
        # the string the testbench's frames are built with (Makefile, i2cLoadArgs)
        self.assertEqual(loadArgs(0, 2),
                         "--clkDiv 2 --inBase 0 --outBase 0 --outCount 1 --setBase 0 --setCount 1 --sideBase 1 --jmpPin 0 "
                         "--inShift left --outShift left --autoPush 8 --autoPull 16 --pinsDirInit 0x3 --oeInvert 0x3")

    def testSdaOnPadOneMovesEveryPinSetting(self):
        args = loadArgs(1, 42).split()
        value = lambda name: args[args.index(name) + 1]
        self.assertEqual([value(n) for n in ("--inBase", "--outBase", "--setBase", "--sideBase", "--jmpPin")], ["1", "1", "1", "2", "1"])
        self.assertEqual((value("--pinsDirInit"), value("--oeInvert"), value("--clkDiv")), ("0x6", "0x6", "42"))

    def testEveryAllowedPad(self):
        for pad in range(4):
            args = loadArgs(pad).split()
            self.assertEqual(args[args.index("--pinsDirInit") + 1], hex(3 << pad))


class FakeLink:
    """Records data frames, answers with scripted acknowledgement statuses and RX words."""

    def __init__(self, statuses=(), rx=()):
        self.statuses, self.rx, self.sent = list(statuses), list(rx), []

    def send(self, frame):
        self.sent.append(frame)

    def expectAck(self, timeout=1.0, engine=0):
        return self.statuses.pop(0) if self.statuses else 0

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
        self.assertEqual(words16(i2c.endMarkerWords()), [0x0400, 0xA042, 0x4068])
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
        self.assertEqual((len(t.words), t.rxCount, t.reads), (14, 5, []))
        self.assertEqual(t.sent, [0xA0, 0x10, 0xAB, 0xCD, 0x00])      # the last is the end marker
        t = i2c.writeReadTransaction(0x50, b"\x10", 3)
        self.assertEqual((len(t.words), t.rxCount, t.reads), (21, 7, [3, 4, 5]))
        self.assertEqual(t.sent[:3], [0xA0, 0x10, 0xA1])
        t = i2c.writeTransaction(0x50, b"\x01", stop=False)
        self.assertEqual(len(t.words), 8)
        t = i2c.probeTransaction(0x52)
        self.assertEqual((len(t.words), t.rxCount), (11, 2))

    def testChunks(self):
        self.assertEqual([len(c) for c in i2c.chunks(list(range(18)))], [8, 8, 2])
        self.assertEqual(i2c.chunks([]), [])


class RunTest(unittest.TestCase):
    def testWriteEchoesChecked(self):
        t = i2c.writeTransaction(0x50, bytes([0x10, 0xAB]))
        link = FakeLink(rx=[0xA0, 0x10, 0xAB, 0x00])
        self.assertEqual(i2c.run(link, t), b"")
        self.assertEqual(len(link.sent), 2)          # 13 words: two frames

    def testReadReturnsTheSlaveBytes(self):
        t = i2c.writeReadTransaction(0x50, b"\x10", 2)
        link = FakeLink(rx=[0xA0, 0x10, 0xA1, 0x55, 0x66, 0x00])
        self.assertEqual(i2c.run(link, t), bytes([0x55, 0x66]))

    def testBusErrorOnWrongEcho(self):
        t = i2c.writeTransaction(0x50, b"\x10")
        with self.assertRaisesRegex(i2c.I2cError, "bus error: sent a0 but SDA read a1"):
            i2c.run(FakeLink(rx=[0xA1, 0x10, 0x00]), t)

    def testMissingEndMarkerMeansNoAcknowledge(self):
        # a NAK echoes the address byte and then halts the program: no end marker follows
        t = i2c.probeTransaction(0x52)
        with self.assertRaisesRegex(i2c.I2cError, "no acknowledge"):
            i2c.run(FakeLink(rx=[0xA4]), t)

    def testProbe(self):
        self.assertTrue(i2c.runProbe(FakeLink(rx=[0xA0, 0x00]), 0x50))
        self.assertFalse(i2c.runProbe(FakeLink(rx=[0xA4]), 0x52))     # echo only
        self.assertFalse(i2c.runProbe(FakeLink(rx=[]), 0x52))

    def testFullFifoIsRetried(self):
        link = FakeLink(statuses=[6, 6, 0], rx=[0xA0])
        i2c.sendWords(link, i2c.probeTransaction(0x50).words[:8], pause=0)   # one frame
        self.assertEqual(len(link.sent), 3)           # the same frame, three times
        self.assertEqual(link.sent[0], link.sent[2])

    def testDamagedFrameIsResent(self):
        for status in (1, 4):               # bad checksum, timeout
            link = FakeLink(statuses=[status, 0])
            i2c.sendWords(link, [0], pause=0)
            self.assertEqual(len(link.sent), 2)
            self.assertEqual(link.sent[0], link.sent[1])

    def testRefusedFrameReportsItsStatus(self):
        link = FakeLink(statuses=[2])       # bad type: not worth resending
        with self.assertRaisesRegex(LinkError, "refused: bad frame type"):
            i2c.sendWords(link, [0], pause=0)
        self.assertEqual(len(link.sent), 1)

    def testRoundTrip(self):
        # a register file behind a fake link: echoes of the write, then of the write-read
        rng = random.Random(5)
        data = bytes(rng.randrange(256) for _ in range(4))
        rx = [0xA0, 0x20] + list(data) + [0x00] + [0xA0, 0x20, 0xA1] + list(data) + [0x00]
        sent, received = i2c.roundTrip(FakeLink(rx=rx), 0x50, 0x20, 4, seed=5)
        self.assertEqual((sent, received), (data, data))

    def testStuckFifoGivesUp(self):
        link = FakeLink(statuses=[6] * 100)
        with self.assertRaisesRegex(LinkError, "stayed full"):
            i2c.sendWords(link, [0], retries=5, pause=0)


if __name__ == "__main__":
    unittest.main()
