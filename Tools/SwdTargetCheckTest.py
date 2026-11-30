#!/usr/bin/env python3
"""Unit tests for SwdTargetCheck.py (run: python3 Tools/SwdTargetCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioSwd import rxCount, scriptPhases
from PioSwdTest import FakeLink, FakeTarget
from SwdTargetCheck import EXPECTED_WORDS, IGNORE_TURNAROUND, TARGET_ID, checkPico, expectedCounts, parsePicoLine, runScript

LINE = ("SwdTarget: clocks=1000 resets=2 badRequests=1 tsels=1 selected=1 requests=6 waits=1 oks=4 "
        "dataParityErrors=0 ctrlStat=50000000 select=00000010 lastWriteData=00000010")
ZERO = {"clocks": 0, "resets": 0, "badRequests": 0, "tsels": 0, "selected": 0, "requests": 0, "waits": 0, "oks": 0,
        "dataParityErrors": 0, "ctrlStat": 0, "select": 0, "lastWriteData": 0}


def goodAfter(phases):
    return dict(parsePicoLine(LINE), clocks=expectedCounts(phases)["clocks"])


class SwdTargetCheckTest(unittest.TestCase):
    def testParseLine(self):
        parsed = parsePicoLine("noise " + LINE + "\r")
        self.assertEqual((parsed["clocks"], parsed["selected"], parsed["ctrlStat"], parsed["select"]), (1000, 1, 0x50000000, 0x10))
        self.assertIsNone(parsePicoLine("SwdTarget: SWCLK GP16, SWDIO GP18"))
        self.assertIsNone(parsePicoLine("SwdTargetPio: step cycles max=46 avg=39 over 100 clocks"))

    def testExpectedWordsMatchTheScript(self):
        phases = scriptPhases(TARGET_ID)
        self.assertEqual(len(EXPECTED_WORDS), sum(rxCount(p) for p in phases))

    def testExpectedWordsDecodeAsTheScript(self):
        # the READ(4) words: bit 0 (word >> 28) is the turnaround, which reads the pulled-up line as 1, then the 3 ack bits
        ack = lambda word: (word >> 29) & 7
        self.assertEqual(ack(EXPECTED_WORDS[2]), 0b010)                       # DPIDR request: WAIT
        self.assertEqual([ack(EXPECTED_WORDS[i]) for i in (4, 7, 9, 12)], [0b001] * 4)   # the four OK acknowledges
        self.assertEqual(EXPECTED_WORDS[0], 0xF0000000)                       # TARGETSEL: nobody answers, the line floats high
        self.assertEqual(EXPECTED_WORDS[5], 0x0BC12477)                       # the IDCODE
        self.assertEqual(EXPECTED_WORDS[10], 0xF0000000)                      # CTRL/STAT 50000000 and the two ack bits it requests
        for i in (1, 3, 6, 8, 11, 13):
            self.assertEqual(EXPECTED_WORDS[i], 0x80000000)                   # turnaround reads (and parity 0) from the top

    def testTheTurnaroundBitOfTheReadTailsIsIgnored(self):
        self.assertEqual(sorted(IGNORE_TURNAROUND), [6, 11])
        for index in IGNORE_TURNAROUND:
            self.assertEqual(EXPECTED_WORDS[index], 0x80000000)               # parity 0, turnaround 1
        # a line that is still low reads 0 there: accepted; a wrong parity bit (bit 30) is not
        class OneWord:
            def __init__(self, words):
                self.words = words
        from SwdTargetCheck import runScript as run
        phases = scriptPhases(TARGET_ID)
        import SwdTargetCheck as check
        original = check.exchange
        try:
            def fake(link, phase, timeout=2.0):
                fake.calls += 1
                return fake.answers[fake.calls - 1]
            fake.calls = 0
            wanted = [list(EXPECTED_WORDS)]
            for index in IGNORE_TURNAROUND:
                wanted[0][index] &= ~0x80000000                                   # the slow pull-up
            fake.answers = [wanted[0]] + [[] for _ in phases[1:]]
            check.exchange = fake
            problems, _ = run(None, phases)
            self.assertEqual(problems, [])
            wanted[0][6] |= 0x40000000                                            # parity bit wrong
            fake.calls = 0
            problems, _ = run(None, phases)
            self.assertEqual(len(problems), 1)
        finally:
            check.exchange = original

    def testAWrongWordIsReported(self):
        problems, _ = runScript(FakeLink(FakeTarget(waits=0)), scriptPhases(TARGET_ID))   # no WAIT: the answers shift
        self.assertGreater(len(problems), 0)

    def testGoodRunHasNoProblems(self):
        phases = scriptPhases(TARGET_ID)
        self.assertEqual(checkPico(expectedCounts(phases), ZERO, goodAfter(phases)), [])

    def testASecondBadRequestIsAccepted(self):
        phases = scriptPhases(TARGET_ID)
        after = dict(goodAfter(phases), badRequests=2)
        self.assertEqual(checkPico(expectedCounts(phases), ZERO, after), [])

    def testCountersAreDeltas(self):
        phases = scriptPhases(TARGET_ID)
        clocks = expectedCounts(phases)["clocks"]
        before = dict(ZERO, clocks=5000, resets=4, badRequests=3, tsels=2, requests=12, waits=2, oks=8)
        after = dict(parsePicoLine(LINE), clocks=5000 + clocks, resets=6, badRequests=4, tsels=3, requests=18, waits=3, oks=12)
        self.assertEqual(checkPico(expectedCounts(phases), before, after), [])

    def testWrongCountsAreReported(self):
        phases = scriptPhases(TARGET_ID)
        after = dict(goodAfter(phases), waits=0, oks=5, dataParityErrors=1, select=0)
        problems = checkPico(expectedCounts(phases), ZERO, after)
        self.assertEqual(len(problems), 4)
        self.assertTrue(any("waits" in p for p in problems))


if __name__ == "__main__":
    unittest.main()
