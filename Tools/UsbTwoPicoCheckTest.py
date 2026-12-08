#!/usr/bin/env python3
"""Unit tests for UsbTwoPicoCheck.py (run: python3 Tools/UsbTwoPicoCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioUsbNrzi import TwoEngineRecordingLink
from UsbDeviceModel import UsbDevice
from UsbPicoCheck import CountingDevice
from UsbPicoCheckTest import FakePicoLog
from UsbTwoPicoCheck import runCheck


class UsbTwoPicoCheckTest(unittest.TestCase):
    def testAWholeRunAgainstTheModel(self):
        device = CountingDevice()
        link = TwoEngineRecordingLink(device)
        self.assertEqual(runCheck(link, lambda text: None, FakePicoLog(device), realTime=False), [])

    def testADeviceThatMissedAReportIsReported(self):
        device = CountingDevice()
        link = TwoEngineRecordingLink(device)
        log = FakePicoLog(device)
        original = log.latest

        def broken(seconds=0.0):
            counters = original(seconds)
            if log.calls > 1:
                counters["reports"] -= 1
            return counters
        log.latest = broken
        problems = runCheck(link, lambda text: None, log, realTime=False)
        self.assertEqual(len(problems), 1)
        self.assertIn("reports", problems[0])

    def testNoReportLineIsReported(self):
        class Silent:
            def latest(self, seconds=0.0):
                return None
        self.assertEqual(len(runCheck(TwoEngineRecordingLink(UsbDevice()), lambda text: None, Silent(), realTime=False)), 1)


if __name__ == "__main__":
    unittest.main()
