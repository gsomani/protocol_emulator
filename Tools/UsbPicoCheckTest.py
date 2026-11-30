#!/usr/bin/env python3
"""Unit tests for UsbPicoCheck.py (run: python3 Tools/UsbPicoCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioUsb import RecordingLink
from UsbDeviceModel import CONFIG_DESCRIPTOR, DEVICE_DESCRIPTOR, UsbDevice, report
from UsbPicoCheck import FIELDS, POLLS, checkDescriptors, checkPico, checkReports, expectedPackets, parsePicoLine, runCheck

LINE = "UsbDevicePio: packets=100 bad=0 resets=2 setups=12 reports=8 address=5 config=1"
ZERO = {name: 0 for name in FIELDS}


class FakePicoLog:
    """The Pico's counters, as a device model that has been through the same run would show them."""

    def __init__(self, device):
        self.device, self.calls = device, 0

    def latest(self, seconds=0.0):
        self.calls += 1
        if self.calls == 1:
            return dict(ZERO)
        d = self.device
        return {"packets": d.handled, "bad": 0, "resets": 1, "setups": 6, "reports": d.counter, "address": d.address, "config": d.config}


class CountingDevice(UsbDevice):
    handled = 0

    def handle(self, packet):
        self.handled += 1
        return super().handle(packet)


class UsbPicoCheckTest(unittest.TestCase):
    def testParseLine(self):
        parsed = parsePicoLine("noise " + LINE + "\r")
        self.assertEqual((parsed["packets"], parsed["resets"], parsed["address"], parsed["config"]), (100, 2, 5, 1))
        self.assertIsNone(parsePicoLine("UsbDevicePio: D+ GP18, D- GP19, device on core 1"))

    def testDescriptors(self):
        found = {"deviceHead": DEVICE_DESCRIPTOR[:8], "device": DEVICE_DESCRIPTOR, "config": CONFIG_DESCRIPTOR}
        self.assertEqual(checkDescriptors(found), [])
        self.assertEqual(len(checkDescriptors(dict(found, device=DEVICE_DESCRIPTOR[:-1] + b"\x02"))), 1)

    def testReports(self):
        self.assertEqual(checkReports([report(7), report(8), report(9)]), [])
        self.assertEqual(len(checkReports([report(7), report(9)])), 1)                       # a report was lost
        self.assertEqual(len(checkReports([report(7), None])), 1)
        self.assertEqual(len(checkReports([bytes([1, 2, 0x55, 0xAA, 0, 0, 0, 0])])), 1)      # the complement is wrong

    def testCountersAreDeltas(self):
        before = {"packets": 500, "bad": 3, "resets": 4, "setups": 30, "reports": 20, "address": 5, "config": 1}
        after = dict(before, packets=500 + expectedPackets(POLLS), resets=5, setups=36, reports=24)
        self.assertEqual(checkPico(before, after, POLLS), [])

    def testRetriesAreAddedToTheExpectedCounters(self):
        before = dict(ZERO)
        after = dict(address=5, config=1, packets=expectedPackets(POLLS) + 2, bad=0, resets=1, setups=7, reports=POLLS)
        self.assertEqual(checkPico(before, after, POLLS, extraPackets=2, extraSetups=1), [])
        self.assertEqual(len(checkPico(before, after, POLLS)), 2)                    # without the retries it would be a mismatch

    def testWrongCountersAreReported(self):
        after = {"packets": 3, "bad": 2, "resets": 0, "setups": 6, "reports": POLLS, "address": 0, "config": 0}
        problems = checkPico(ZERO, after, POLLS)
        self.assertEqual(len(problems), 4)                                                    # packets, bad, resets, address and configuration
        self.assertTrue(any("bad" in p for p in problems))

    def testAWholeRunAgainstTheModel(self):
        device = CountingDevice()
        link = RecordingLink(device)
        link.bus.device = device
        from PioUsb import UsbHost
        UsbHost.RESET_US = 0
        try:
            self.assertEqual(runCheck(link, lambda text: None, FakePicoLog(device)), [])
        finally:
            UsbHost.RESET_US = 12000

    def testNoPicoLine(self):
        class Silent:
            def latest(self, seconds=0.0):
                return None
        self.assertTrue(any("no report line" in p for p in runCheck(None, print, Silent())))


if __name__ == "__main__":
    unittest.main()
