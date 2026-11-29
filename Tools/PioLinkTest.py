#!/usr/bin/env python3
"""Unit tests for PioLink.py with a fake serial port (run: python3 Tools/PioLinkTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrameTest import ack, rxData
from PioLink import Link, LinkError


class FakePort:
    """Returns the queued bytes a few at a time; remembers what was written."""

    def __init__(self, incoming=b"", chunk=3):
        self.incoming, self.chunk, self.written = incoming, chunk, b""

    def read(self, count):
        out, self.incoming = self.incoming[:self.chunk], self.incoming[self.chunk:]
        return out

    def write(self, data):
        self.written += data

    def flush(self):
        pass

    closed = False

    def close(self):
        self.closed = True


class LinkTest(unittest.TestCase):
    def testWithClosesThePortEvenOnError(self):
        port = FakePort()
        with self.assertRaises(RuntimeError), Link(port):
            raise RuntimeError("boom")
        self.assertTrue(port.closed)

    def testExpectAckAcrossSmallReads(self):
        link = Link(FakePort(ack(0)))
        self.assertEqual(link.expectAck(1.0), 0)

    def testExpectOkReportsStatus(self):
        link = Link(FakePort(ack(6)))
        with self.assertRaisesRegex(LinkError, "TX FIFO full"):
            link.expectOk("data frame")

    def testNoAckTimesOut(self):
        with self.assertRaisesRegex(LinkError, "no acknowledgement"):
            Link(FakePort(b"")).expectAck(0.05)

    def testReadWordsAcrossFrames(self):
        link = Link(FakePort(rxData([1, 2]) + rxData([3]) + rxData([4, 5, 6])))
        self.assertEqual(link.readWords(6, 1.0), [1, 2, 3, 4, 5, 6])

    def testReadWordsTimeout(self):
        with self.assertRaisesRegex(LinkError, "got 2 of 4"):
            Link(FakePort(rxData([1, 2]))).readWords(4, 0.05)

    def testAckBeforeWordsAreKeptInOrder(self):
        link = Link(FakePort(ack(0) + rxData([9])))
        self.assertEqual(link.expectAck(1.0), 0)
        self.assertEqual(link.readWords(1, 1.0), [9])

    def testDataBeforeAckIsKept(self):
        link = Link(FakePort(rxData([7, 8]) + ack(0) + rxData([9])))
        self.assertEqual(link.expectAck(1.0), 0)
        self.assertEqual(link.readWords(3, 1.0), [7, 8, 9])

    def testExtraWordsStayForTheNextRead(self):
        link = Link(FakePort(rxData([1, 2, 3, 4])))
        self.assertEqual(link.readWords(2, 1.0), [1, 2])
        self.assertEqual(link.readWords(2, 1.0), [3, 4])

    def testSendWritesTheFrame(self):
        port = FakePort()
        Link(port).send(b"\xA5\x5A")
        self.assertEqual(port.written, b"\xA5\x5A")


if __name__ == "__main__":
    unittest.main()
