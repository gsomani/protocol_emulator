#!/usr/bin/env python3
"""Unit tests for UartPicoCheck.py (run: python3 Tools/UartPicoCheckTest.py)."""

import sys
import unittest
from unittest import mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PicoSupport import loadProgram
from PioUart import testBytes
from UartPicoCheck import FIELDS, TX_ROUNDS, checkFpgaToPico, checkPicoToFpga, parsePicoLine

LINE = "PioUartPartner: sent=120 rxBytes=800 rxFrames=200 rxBad=0 rxSeqBreaks=1"
ZERO = {name: 0 for name in FIELDS}


class UartPicoCheckTest(unittest.TestCase):
    def testParseLine(self):
        parsed = parsePicoLine("noise " + LINE + "\r")
        self.assertEqual((parsed["sent"], parsed["rxBytes"], parsed["rxFrames"], parsed["rxBad"], parsed["rxSeqBreaks"]), (120, 800, 200, 0, 1))
        self.assertIsNone(parsePicoLine("PioUartPartner: TX GP16, RX GP26"))

    def testAGoodPicoToFpgaStream(self):
        self.assertEqual(checkPicoToFpga(testBytes(17, 40), 160), [])

    def testAStreamThatStartsMidFrame(self):
        self.assertEqual(checkPicoToFpga(testBytes(3, 41)[2:162], 160), [])

    def testADamagedStreamIsReported(self):
        data = bytearray(testBytes(0, 40))
        data[50] ^= 0xFF
        self.assertGreater(len(checkPicoToFpga(bytes(data), 160)), 0)

    def testAShortStreamIsReported(self):
        self.assertTrue(any("byte(s) arrived" in p for p in checkPicoToFpga(testBytes(0, 39), 160)))

    def testAGoodFpgaToPicoRun(self):
        after = dict(ZERO, rxBytes=4 * TX_ROUNDS, rxFrames=TX_ROUNDS, rxSeqBreaks=1)
        self.assertEqual(checkFpgaToPico(ZERO, after, TX_ROUNDS), [])

    def testCountersAreDeltas(self):
        before = dict(ZERO, sent=50, rxBytes=1000, rxFrames=250, rxBad=3, rxSeqBreaks=4)
        after = dict(before, rxBytes=1000 + 4 * TX_ROUNDS, rxFrames=250 + TX_ROUNDS, rxSeqBreaks=5)
        self.assertEqual(checkFpgaToPico(before, after, TX_ROUNDS), [])

    def testWrongCountersAreReported(self):
        after = dict(ZERO, rxBytes=4 * TX_ROUNDS - 1, rxFrames=TX_ROUNDS - 1, rxBad=2, rxSeqBreaks=3)
        self.assertEqual(len(checkFpgaToPico(ZERO, after, TX_ROUNDS)), 4)


class LoadBaudTest(unittest.TestCase):
    def testTheBaudRateReachesTheLoader(self):
        with mock.patch("subprocess.run", return_value=mock.Mock(returncode=0)) as run:
            loadProgram("UartTx.pio", "port", "--outBase 1", baud=115200)
        command = run.call_args.args[0]
        self.assertEqual(command[command.index("--baud") + 1], "115200")


if __name__ == "__main__":
    unittest.main()
