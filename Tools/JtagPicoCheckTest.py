#!/usr/bin/env python3
"""Unit tests for JtagPicoCheck.py (run: python3 Tools/JtagPicoCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from JtagPicoCheck import checkPico, expectedCounts, parsePicoLine, runScript
from PioJtag import scriptPhases
from PioJtagTest import FakeLink, FakeTap

LINE = ("JtagTap: clocks=196 resets=2 irScans=2 drScans=5 irBits=8 drBits=136 lastIr=f "
        "user=12345678 lastUserWrite=12345678")
ZERO = {"clocks": 0, "resets": 0, "irScans": 0, "drScans": 0, "irBits": 0, "drBits": 0,
        "lastIr": 1, "user": 0, "lastUserWrite": 0}


class JtagPicoCheckTest(unittest.TestCase):
    def testParseLine(self):
        parsed = parsePicoLine("noise " + LINE + "\r")
        self.assertEqual(parsed["clocks"], 196)
        self.assertEqual(parsed["lastIr"], 0xF)
        self.assertEqual(parsed["user"], 0x12345678)
        self.assertIsNone(parsePicoLine("JtagTap: TCK GP16, TDI GP18, TMS GP19, TDO GP20"))

    def testExpectedCountsMatchTheSimulationTestbench(self):
        expected = expectedCounts(scriptPhases())
        self.assertEqual((expected["clocks"], expected["irScans"], expected["irBits"], expected["drScans"], expected["drBits"]),
                         (196, 2, 8, 5, 136))

    def testGoodRunHasNoProblems(self):
        after = parsePicoLine(LINE)
        self.assertEqual(checkPico(expectedCounts(scriptPhases()), ZERO, after), [])

    def testOneResetEntryIsAlsoGood(self):
        after = dict(parsePicoLine(LINE), resets=1)
        self.assertEqual(checkPico(expectedCounts(scriptPhases()), ZERO, after), [])

    def testExtraClocksAreReported(self):
        after = dict(parsePicoLine(LINE), clocks=198)
        problems = checkPico(expectedCounts(scriptPhases()), ZERO, after)
        self.assertEqual(len(problems), 1)
        self.assertIn("clocks", problems[0])

    def testCountersAreDeltas(self):
        before = dict(ZERO, clocks=1000, irScans=7, drScans=9, irBits=28, drBits=300, resets=3)
        after = dict(parsePicoLine(LINE), clocks=1196, irScans=9, drScans=14, irBits=36, drBits=436, resets=5)
        self.assertEqual(checkPico(expectedCounts(scriptPhases()), before, after), [])

    def testWrongRegisterValuesAreReported(self):
        after = dict(parsePicoLine(LINE), user=0, lastIr=1)
        self.assertEqual(len(checkPico(expectedCounts(scriptPhases()), ZERO, after)), 2)

    def testARerunOnATapThatKeepsItsUserRegisterPasses(self):
        tap = FakeTap()
        tap.user = 0x12345678                       # what the previous run left in the Pico
        self.assertEqual(runScript(FakeLink(tap), scriptPhases(), 0x12345678), ([], 7))
        tap = FakeTap()
        tap.user = 0x12345678
        problems, _ = runScript(FakeLink(tap), scriptPhases(), 0)     # assuming a fresh TAP would be reported
        self.assertEqual(len(problems), 1)

    def testScriptPassesAgainstTheFakeTapAndFailsWithAStuckTdo(self):
        problems, checked = runScript(FakeLink(FakeTap()), scriptPhases())
        self.assertEqual((problems, checked), ([], 7))
        problems, _ = runScript(FakeLink(FakeTap(tdoStuck=1)), scriptPhases())
        self.assertGreater(len(problems), 0)


if __name__ == "__main__":
    unittest.main()
