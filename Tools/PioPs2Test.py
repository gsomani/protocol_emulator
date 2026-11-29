#!/usr/bin/env python3
"""Unit tests for PioPs2.py with a fake serial port (run: python3 Tools/PioPs2Test.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrame import buildDataFrame
from PioFrameTest import ack, rxData
from PioLink import Link
from PioPs2 import (
    FRAME_SHIFT,
    SEND_DONE,
    Ps2Error,
    decodeFrame,
    oddParityBit,
    receiveBytes,
    receiveFrames,
    sendByte,
    txWord,
)


def words(values):
    return rxData(values)


def deviceWord(byte, parity=None, start=0, stop=1):
    """The word the Ps2 program pushes for a frame from the device."""
    parity = oddParityBit(byte) if parity is None else parity
    bits = start | (byte << 1) | (parity << 9) | (stop << 10)
    return bits << FRAME_SHIFT


class FakePort:
    def __init__(self, incoming=b""):
        self.incoming, self.written = incoming, b""

    def read(self, count):
        out, self.incoming = self.incoming[:64], self.incoming[64:]
        return out

    def write(self, data):
        self.written += data

    def flush(self):
        pass

    def close(self):
        pass


class Ps2Test(unittest.TestCase):
    def testOddParity(self):
        self.assertEqual(oddParityBit(0x00), 1)     # no ones: parity makes it odd
        self.assertEqual(oddParityBit(0x01), 0)
        self.assertEqual(oddParityBit(0xFF), 1)     # eight ones
        self.assertEqual(oddParityBit(0xED), 1)     # 11101101 has six ones, so the parity bit is 1

    def testTxWordLayout(self):
        word = txWord(0xFA)
        self.assertEqual(word & 0xFF, 0xFA)
        self.assertEqual((word >> 9) & 1, 1)         # stop bit
        ones = (word & 0x1FF).bit_count()
        self.assertEqual(ones % 2, 1)                # odd parity over data + parity bit
        bad = txWord(0xFA, badParity=True)
        self.assertEqual((bad & 0x1FF).bit_count() % 2, 0)
        self.assertNotEqual(word, 0)

    def testDecodeGoodFrame(self):
        frame = decodeFrame(deviceWord(0x1C))
        self.assertEqual(frame.byte, 0x1C)
        self.assertTrue(frame.ok)

    def testDecodeReportsEachFault(self):
        self.assertFalse(decodeFrame(deviceWord(0x1C, parity=1 - oddParityBit(0x1C))).parityOk)
        self.assertFalse(decodeFrame(deviceWord(0x1C, start=1)).startOk)
        self.assertFalse(decodeFrame(deviceWord(0x1C, stop=0)).stopOk)

    def testReceiveBytes(self):
        link = Link(FakePort(words([deviceWord(0xFA), deviceWord(0xAA)])))
        self.assertEqual(receiveBytes(link, 2), b"\xFA\xAA")

    def testReceiveBytesRaisesOnParityError(self):
        link = Link(FakePort(words([deviceWord(0x1C, parity=1 - oddParityBit(0x1C))])))
        with self.assertRaisesRegex(Ps2Error, "parity"):
            receiveBytes(link, 1)

    def testReceiveFramesRejectsTheDoneMarker(self):
        link = Link(FakePort(words([SEND_DONE])))
        with self.assertRaisesRegex(Ps2Error, "send-done"):
            receiveFrames(link, 1)

    def testSendByteWaitsForTheMarker(self):
        port = FakePort(ack(0) + words([SEND_DONE]))
        early = sendByte(Link(port), 0xED)
        self.assertEqual(early, [])
        self.assertEqual(port.written, buildDataFrame([txWord(0xED)]))

    def testSendByteReportsEarlyFrames(self):
        port = FakePort(ack(0) + words([deviceWord(0x11), SEND_DONE]))
        early = sendByte(Link(port), 0xED)
        self.assertEqual([f.byte for f in early], [0x11])


if __name__ == "__main__":
    unittest.main()
