#!/usr/bin/env python3
"""Unit tests for JtagDueCheck.py with a fake ARM JTAG-DP (run: python3 Tools/JtagDueCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from JtagDueCheck import (
    ACK_OK,
    ACK_WAIT,
    DP_CTRLSTAT,
    DP_RDBUFF,
    DP_SELECT,
    DpError,
    checkIdcode,
    checkPowerUp,
    decodeIdcode,
    dpTransfer,
    dpaccRequest,
    parseDpacc,
    runChecks,
)
from PioJtag import reset
from PioSwd import CDBGPWRUPACK, CSYSPWRUPACK
from PioJtagTest import FakeLink, FakeTap

DUE_IDCODE = 0x4BA00477


class FakeDp(FakeTap):
    """An ARM JTAG-DP: IR 0xE IDCODE, 0xA DPACC (35 bits), 0x8 ABORT (35 bits), 0xF BYPASS. The ack and read data
    of a DPACC request come back in the next scan, like the real thing."""

    def __init__(self, waits=0, ack=ACK_OK, wrongPattern=False):
        super().__init__()
        self.ir = self.resetIr = 0xE
        self.waits, self.forcedAck, self.pending, self.ctrlStat, self.select = waits, ack, 0, 0, 0
        self.lastAck, self.aborts, self.wrongPattern = ACK_OK, [], wrongPattern

    def length(self):
        return 32 if self.ir == 0xE else 35 if self.ir in (0xA, 0x8) else 1

    def captureDr(self):
        if self.ir == 0xE:
            self.dr = DUE_IDCODE
        elif self.ir == 0xA:
            self.dr = (self.pending << 3) | self.lastAck
        else:
            self.dr = 0

    def updateDr(self):
        if self.ir == 0x8:
            self.aborts.append(self.dr >> 3)
        elif self.ir == 0xA:
            read, addr, data = self.dr & 1, ((self.dr >> 1) & 3) << 2, self.dr >> 3
            if self.waits > 0 and addr != DP_RDBUFF:
                self.waits -= 1
                self.lastAck = ACK_WAIT
                return
            self.lastAck = self.forcedAck
            if addr == DP_RDBUFF:
                return
            if read:
                self.pending = (self.ctrlStat | (self.ctrlStat >> 28 & 1) << 29 | (self.ctrlStat >> 30 & 1) << 31) \
                    if addr == DP_CTRLSTAT else self.select
            elif addr == DP_CTRLSTAT:
                self.ctrlStat = data
            elif addr == DP_SELECT:
                self.select = data


class JtagDueCheckTest(unittest.TestCase):
    def testIdcodeFields(self):
        fields = decodeIdcode(DUE_IDCODE)
        self.assertEqual((fields["version"], fields["partno"], fields["designer"], fields["rao"]), (4, 0xba00, 0x23B, 1))
        self.assertEqual(checkIdcode(DUE_IDCODE), [])

    def testBadIdcodesAreReported(self):
        self.assertEqual(len(checkIdcode(0x12345678)), 2)        # bit 0 clear, wrong designer
        self.assertEqual(len(checkIdcode(0x1BA00477)), 0)

    def testDpaccPacking(self):
        self.assertEqual(dpaccRequest(False, DP_CTRLSTAT, 0x50000000), (0x50000000 << 3) | (1 << 1))
        self.assertEqual(dpaccRequest(True, DP_RDBUFF), 0b111)
        self.assertEqual(parseDpacc((0xDEADBEEF << 3) | ACK_OK), (ACK_OK, 0xDEADBEEF))

    def testPowerUpAcks(self):
        self.assertEqual(checkPowerUp(CDBGPWRUPACK | CSYSPWRUPACK), [])
        self.assertEqual(len(checkPowerUp(0)), 2)

    def testWholeCheckPassesAgainstAGoodDp(self):
        lines = []
        problems, idcode = runChecks(FakeLink(FakeDp()), lines.append)
        self.assertEqual(problems, [])
        self.assertEqual(idcode, DUE_IDCODE)
        self.assertTrue(any("CTRL/STAT f0000000" in line for line in lines))

    def testAbortClearsTheErrors(self):
        tap = FakeDp()
        runChecks(FakeLink(tap), lambda _: None)
        self.assertEqual(tap.aborts, [0x1E])

    def testWaitIsRetried(self):
        problems, _ = runChecks(FakeLink(FakeDp(waits=3)), lambda _: None)
        self.assertEqual(problems, [])

    def testWaitForeverGivesUp(self):
        link = FakeLink(FakeDp(waits=100))
        reset(link)
        with self.assertRaisesRegex(DpError, "WAIT"):
            dpTransfer(link, True, DP_CTRLSTAT, retries=4)

    def testFaultIsReported(self):
        problems, _ = runChecks(FakeLink(FakeDp(ack=0b100)), lambda _: None)
        self.assertEqual(len(problems), 1)
        self.assertIn("bad acknowledge", problems[0])

    def testNoTargetIsReportedAsProblems(self):
        tap = FakeTap(tdoStuck=1)
        with self.assertRaisesRegex(Exception, "no IDCODE"):
            runChecks(FakeLink(tap), lambda _: None)

    def testAChainOfTwoFailsTheBypassCheck(self):
        class Two(FakeDp):
            def clock(self, tdi, tms):                      # a second bypass bit behind the first
                tdo = super().clock(tdi, tms)
                return tdo
        tap = Two()
        original = tap.length
        tap.length = lambda: 2 if tap.ir == 0xF else original()
        problems, _ = runChecks(FakeLink(tap), lambda _: None)
        self.assertTrue(any("BYPASS" in p for p in problems))


if __name__ == "__main__":
    unittest.main()
