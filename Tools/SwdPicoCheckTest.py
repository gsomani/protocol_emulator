#!/usr/bin/env python3
"""Unit tests for SwdPicoCheck.py (run: python3 Tools/SwdPicoCheckTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from SwdPicoCheck import CANDIDATES, checkDpidr, checkPowerUp, decodeDpidr


class SwdPicoCheckTest(unittest.TestCase):
    def testDecodeTheRp2040Dpidr(self):
        fields = decodeDpidr(0x0BC12477)
        self.assertEqual(fields["designer"], 0x23B)
        self.assertEqual(fields["version"], 2)                # DPv2: multidrop
        self.assertEqual(fields["min"], 1)
        self.assertEqual(fields["partno"], 0xBC)
        self.assertEqual(fields["rao"], 1)
        self.assertEqual(fields["revision"], 0)

    def testPlausibleDpidr(self):
        self.assertEqual(checkDpidr(0x0BC12477), [])
        self.assertEqual(checkDpidr(0x4C013477), [])
        self.assertEqual(checkDpidr(0x00040927), [])          # the RP2350's ID in the Raspberry Pi OpenOCD config

    def testImplausibleDpidrIsReported(self):
        self.assertTrue(checkDpidr(0x0BC12476))               # read-as-one bit clear
        self.assertTrue(checkDpidr(0xFFFFFFFF ^ (0x7FF << 1)))  # designer 0
        self.assertTrue(checkDpidr(0x00000000))

    def testPowerUpAcks(self):
        self.assertEqual(checkPowerUp(0xF0000000), [])
        self.assertEqual(len(checkPowerUp(0x50000000)), 2)
        self.assertEqual(len(checkPowerUp(0xD0000000)), 1)    # CDBGPWRUPACK missing
        self.assertEqual(len(checkPowerUp(0x70000000)), 1)    # CSYSPWRUPACK missing

    def testCandidatesIncludeTheRp2040Core0Id(self):
        self.assertIn(0x01002927, CANDIDATES)
        self.assertIn(0x00040927, CANDIDATES)                 # the RP2350's multidrop ID
        self.assertIsNone(CANDIDATES[0])                      # a single debug port is tried first


if __name__ == "__main__":
    unittest.main()
