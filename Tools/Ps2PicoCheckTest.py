#!/usr/bin/env python3
"""Unit tests for Ps2PicoCheck.py (run: python3 Tools/Ps2PicoCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from Ps2PicoCheck import SCAN_CODES, SEQUENCE, checkPico, expectedReplies, parsePicoLine

LINE = "Ps2Device: rx=12 last=00000000000000000000000000ffedee parityErrors=2 sent=30 inhibits=12"


def counters(received=0, window=b"", parityErrors=0, sent=0, inhibits=0):
    return (received, bytes(16 - len(window)) + window, parityErrors, sent, inhibits)


class Ps2PicoCheckTest(unittest.TestCase):
    def testParseLine(self):
        parsed = parsePicoLine("noise " + LINE + "\r")
        self.assertEqual(parsed[0], 12)
        self.assertEqual(parsed[1][-3:], bytes([0xFF, 0xED, 0xEE]))
        self.assertEqual(parsed[2:], (2, 30, 12))
        self.assertIsNone(parsePicoLine("Ps2Device: CLK GP4, DATA GP5"))

    def testExpectedRepliesFollowTheKeyboardRules(self):
        replies = expectedReplies([(0xFF, False), (0xED, False), (0x02, False), (0xEE, False),
                                   (0xF2, False), (0xF4, False), (0x55, True), (0x10, False)])
        self.assertEqual(replies, [b"\xFA\xAA", b"\xFA", b"\xFA", b"\xEE", b"\xFA\xAB\x83",
                                   b"\xFA" + SCAN_CODES, b"\xFE", b"\xFA"])

    def testLedByteIsAcknowledgedNotInterpreted(self):
        # the byte after ED is a mask: even FF there only gets FA
        self.assertEqual(expectedReplies([(0xED, False), (0xFF, False)]), [b"\xFA", b"\xFA"])

    def testGoodRunHasNoProblems(self):
        sentBytes = bytes(b for b, _ in SEQUENCE)
        replyBytes = sum(len(r) for r in expectedReplies(SEQUENCE))
        after = counters(len(sentBytes), sentBytes[-16:], 1, replyBytes, len(sentBytes))
        self.assertEqual(checkPico(SEQUENCE, counters(), after), [])

    def testEachCounterIsChecked(self):
        sentBytes = bytes(b for b, _ in SEQUENCE)
        replyBytes = sum(len(r) for r in expectedReplies(SEQUENCE))
        good = (len(sentBytes), bytes(16 - len(sentBytes)) + sentBytes, 1, replyBytes, len(sentBytes))
        for index in (0, 2, 3, 4):
            bad = list(good)
            bad[index] += 1
            self.assertTrue(checkPico(SEQUENCE, counters(), tuple(bad)), f"counter {index}")
        wrongWindow = (good[0], bytes(16), good[2], good[3], good[4])
        self.assertTrue(checkPico(SEQUENCE, counters(), wrongWindow))


if __name__ == "__main__":
    unittest.main()
