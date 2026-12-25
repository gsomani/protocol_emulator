#!/usr/bin/env python3
"""Unit tests for PioLink.py with a fake serial port (run: python3 Tools/PioLinkTest.py)."""

import sys
import time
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


def engine1(frame):
    """The same response frame as it comes from engine 1: 10h added to the type, checksum made again."""
    body = bytes([frame[2] | 0x10]) + frame[3:-1]
    return frame[:2] + body + bytes([(-sum(body)) & 0xFF])


class StreamingPort(FakePort):
    """Sends the same frame for ever, as an engine that streams does; gives up after `limit` reads so a test cannot hang."""

    def __init__(self, frame, limit=2.0):
        super().__init__()
        self.frame, self.end = frame, time.monotonic() + limit

    def read(self, count):
        time.sleep(0.001)
        return self.frame if time.monotonic() < self.end else b""


class SlowPort(FakePort):
    """One queued frame every `pause` seconds."""

    def __init__(self, frames, pause):
        super().__init__()
        self.queue, self.pause = list(frames), pause

    def read(self, count):
        time.sleep(self.pause)
        return self.queue.pop(0) if self.queue else b""


class LinkTest(unittest.TestCase):
    def testTheOtherEngineStreamingDoesNotStopTheTimeout(self):
        for wait in (lambda link: link.expectAck(0.05, engine=0), lambda link: link.readWords(1, 0.05, engine=0)):
            link = Link(StreamingPort(engine1(rxData([1]))))
            start = time.monotonic()
            with self.assertRaises(LinkError):
                wait(link)
            self.assertLess(time.monotonic() - start, 1.0)

    def testTheTimeoutStartsAgainWithEveryWord(self):
        link = Link(SlowPort([rxData([i]) for i in range(6)], 0.04))
        self.assertEqual(link.readWords(6, 0.15), list(range(6)))              # 0.24 s in all, never 0.15 s without a word

    def testTheTwoEnginesAreKeptApart(self):
        # engine 1's words and acknowledgement arrive while the link waits for engine 0's acknowledgement
        link = Link(FakePort(engine1(rxData([0xAAAA0001, 0xAAAA0002])) + engine1(ack(0)) + rxData([7]) + ack(6)))
        self.assertEqual(link.expectAck(1.0, engine=0), 6)
        self.assertEqual(link.readWords(2, 1.0, engine=1), [0xAAAA0001, 0xAAAA0002])
        self.assertEqual(link.expectAck(1.0, engine=1), 0)                     # kept from before
        self.assertEqual(link.readWords(1, 1.0), [7])

    def testWordsOfOtherEngineAreNotHandedOver(self):
        link = Link(FakePort(engine1(rxData([5, 6, 7]))))
        with self.assertRaises(LinkError):
            link.readWords(1, 0.05, engine=0)
        self.assertEqual(link.readWords(3, 0.05, engine=1), [5, 6, 7])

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
