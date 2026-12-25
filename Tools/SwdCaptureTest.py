#!/usr/bin/env python3
"""Unit tests for SwdCapture.py: SWD bit streams built from the protocol, then decoded (run: python3 Tools/SwdCaptureTest.py)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioSwd import JTAG_TO_SWD, packet, parity
from SwdCapture import (captureComplete,
    bitsFromWords,
    decode,
    rowsFromCsv,
    rowsFromVcd,
    samplesFromTransitions,
    scanChannels,
    verdict,
    wordsFromText,
)


def bitsOf(value, count):
    """An LSB-first field."""
    return [(value >> i) & 1 for i in range(count)]


def lineReset():
    return [1] * 64 + [0] * 8


def selectSequence():
    return lineReset() + bitsOf(JTAG_TO_SWD, 16) + lineReset()


def readTransaction(address, data, ack=(1, 0, 0), parityBad=False):
    """The bits on SWDIO for a DP register read as a receiver sees them in each SWCLK cycle."""
    bits = bitsOf(packet(False, True, address), 8) + [1] + list(ack)             # request, turnaround, acknowledge
    if ack == (1, 0, 0):
        bits += bitsOf(data, 32) + [parity(data) ^ int(parityBad)] + [1]        # data, parity, turnaround
    else:
        bits += [1]                                                              # turnaround
    return bits + [0] * 8


def writeTransaction(address, data, ack=(1, 0, 0)):
    bits = bitsOf(packet(False, False, address), 8) + [1] + list(ack) + [1]    # request, turnaround, ack, turnaround
    if ack == (1, 0, 0):
        bits += bitsOf(data, 32) + [parity(data)]
    return bits + [0] * 8


def transitionsOf(bits, period=1e-6, targetDrives=False):
    """Analyser rows (time, [swclk, swdio]) for a bit stream: SWCLK low for half a period, SWDIO set as
    it falls (a host bit) or changing after the rising edge before it (a target bit)."""
    rows, t = [(0.0, [1, 1])], 0.0
    lastData = 1
    for bit in bits:
        t += period * 0.2
        rows.append((t, [0, bit]))                                    # falls with the bit (host-driven view)
        rows.append((t + period * 0.5, [1, bit]))                     # rises, the bit still on the line
        t += period * 0.8
        lastData = bit
    rows.append((t + period, [1, lastData]))
    return rows


def words(bits):
    padded = bits + [0] * (-len(bits) % 32)
    return [sum(b << (31 - i) for i, b in enumerate(padded[k:k + 32])) for k in range(0, len(padded), 32)]


class SwdCaptureTest(unittest.TestCase):
    def testWordsAreSplitIntoSamplesTopBitFirst(self):
        self.assertEqual(bitsFromWords([0x80000001])[:2], [1, 0])
        self.assertEqual(bitsFromWords([0x80000001])[-1], 1)

    def testCaptureTextRoundTrip(self):
        text = "noise\nSwdCapture: begin words=3\nSwdCapture: data 80000000 00000001\nSwdCapture: data deadbeef\nSwdCapture: end\n"
        self.assertEqual(wordsFromText(text), [0x80000000, 1, 0xDEADBEEF])
        self.assertIsNone(wordsFromText("SwdCapture: waiting\n"))

    def testResetSelectSequenceAndAnOkRead(self):
        stream = selectSequence() + readTransaction(0x0, 0x0BC12477)
        events, counts = decode(stream)
        texts = [e.text for e in events]
        self.assertEqual(counts["resets"], 2)
        self.assertTrue(any("select sequence" in t for t in texts))
        self.assertTrue(any("request a5: read DP 0 (DPIDR)" in t for t in texts))
        self.assertTrue(any("acknowledge bits 100: OK" in t for t in texts))
        self.assertTrue(any("read data 0bc12477, parity ok" in t for t in texts))
        self.assertEqual((counts["requests"], counts["ok"], counts["silent"]), (1, 1, 0))

    def testSilentTargetIsReported(self):
        stream = selectSequence() + readTransaction(0x0, 0, ack=(1, 1, 1))
        events, counts = decode(stream)
        self.assertEqual((counts["requests"], counts["ok"], counts["silent"]), (1, 0, 1))
        self.assertIn("did not drive it", " ".join(e.text for e in events))
        self.assertIn("nothing answered", verdict(counts))

    def testWaitAndFault(self):
        stream = selectSequence() + readTransaction(0x0, 0, ack=(0, 1, 0)) + readTransaction(0x4, 0, ack=(0, 0, 1))
        _, counts = decode(stream)
        self.assertEqual((counts["wait"], counts["fault"], counts["requests"]), (1, 1, 2))

    def testBadParityInReadData(self):
        events, _ = decode(selectSequence() + readTransaction(0x0, 0x0BC12477, parityBad=True))
        self.assertTrue(any("parity WRONG" in e.text for e in events))

    def testWriteDataAndTargetsel(self):
        stream = selectSequence() + writeTransaction(0xC, 0x01002927) + writeTransaction(0x4, 0x50000000)
        events, counts = decode(stream)
        texts = [e.text for e in events]
        self.assertTrue(any("TARGETSEL data 01002927" in t for t in texts))
        self.assertTrue(any("write data 50000000, parity ok" in t for t in texts))
        self.assertEqual(counts["requests"], 2)

    def testTargetselIsNotCountedAsASilentRead(self):
        stream = selectSequence() + writeTransaction(0xC, 0x01002927) + readTransaction(0x0, 0, ack=(1, 1, 1))
        _, counts = decode(stream)
        self.assertEqual((counts["requests"], counts["targetsel"], counts["silent"]), (2, 1, 1))
        self.assertIn("nothing answered", verdict(counts))

    def testBackToBackTransactionsAreAllFound(self):
        stream = selectSequence() + readTransaction(0x0, 0x0BC12477) + readTransaction(0x4, 0xF0000000) + readTransaction(0x0, 0x0BC12477)
        _, counts = decode(stream)
        self.assertEqual((counts["requests"], counts["ok"]), (3, 3))

    def testAnalyserTransitionsGiveTheSameBits(self):
        stream = selectSequence() + readTransaction(0x0, 0x0BC12477)
        sampled = samplesFromTransitions(transitionsOf(stream))
        self.assertEqual(sampled[:len(stream)], stream)
        _, counts = decode(sampled)
        self.assertEqual((counts["requests"], counts["ok"]), (1, 1))

    def testTargetBitsChangingAfterTheRisingEdgeAreSampledInTheLowPhase(self):
        # SWDIO changes just after each rising edge (a target-driven bit): the middle of the next low phase sees it
        bits = [1, 0, 1, 1, 0, 0, 1]
        period, rows, t, previous = 1e-6, [(0.0, [1, 1])], 0.0, 1
        for bit in bits:
            t += period * 0.5
            rows.append((t, [0, previous]))
            rows.append((t + period * 0.1, [0, bit]))                 # the target's bit arrives while the clock is low
            rows.append((t + period * 0.5, [1, bit]))
            previous, t = bit, t + period * 0.5
        self.assertEqual(samplesFromTransitions(rows), bits)

    def testCsvIsRead(self):
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "capture.csv"
            path.write_text("Time [s], Channel 0, Channel 1\n0.000000000, 1, 1\n0.000001000, 0, 0\n0.000001500, 1, 0\n0.000002000, 0, 1\n0.000002500, 1, 1\n0.000003000, 1, 1\n")
            rows = rowsFromCsv(str(path))
            self.assertEqual(len(rows), 6)
            self.assertEqual(samplesFromTransitions(rows), [0, 1])

    def testScanFindsTheClockAndDataAmongEightChannels(self):
        stream = selectSequence() + readTransaction(0x0, 0x0BC12477)
        two = transitionsOf(stream)
        rows = []
        for i, (t, (clk, dio)) in enumerate(two):
            channels = [0] * 8
            channels[3] = clk                   # SWCLK on channel 3
            channels[5] = dio                   # SWDIO on channel 5
            channels[1] = (i // 3) % 2           # a busy channel that is not SWD
            channels[6] = 1                     # a steady one
            rows.append((t, channels))
        ranked = scanChannels(rows)
        self.assertEqual((ranked[0][1], ranked[0][2]), (3, 5))
        self.assertGreaterEqual(ranked[0][3]["ok"], 1)

    def testScanOfAnIdleCaptureFindsNothing(self):
        rows = [(i * 1e-6, [1, 1, 0, 0]) for i in range(100)]
        self.assertEqual(scanChannels(rows), [])

    def testVcdFromSigrokIsRead(self):
        import tempfile
        vcd = ("$timescale 100 ps $end\n$scope module libsigrok $end\n$var wire 1 ! D0 $end\n$var wire 1 \" D1 $end\n"
               "$upscope $end\n$enddefinitions $end\n#0 1! 1\"\n#10000 0!\n#15000 1!\n#20000 0! 0\"\n#25000 1!\n#30000\n")
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "capture.vcd"
            path.write_text(vcd)
            rows = rowsFromVcd(str(path))
        self.assertEqual(rows[0], (0.0, [1, 1]))
        self.assertEqual(rows[1], (1e-6, [0, 1]))                      # 10000 units of 100 ps
        self.assertEqual(rows[3], (2e-6, [0, 0]))
        self.assertEqual(samplesFromTransitions(rows), [1, 0])         # SWDIO in the middle of each low phase

    def testNoRequestInAnEmptyCapture(self):
        _, counts = decode([1] * 100 + [0] * 10)
        self.assertEqual(counts["requests"], 0)
        self.assertIn("no request", verdict(counts))

    def testWordPackingKeepsTheStreamIntact(self):
        stream = selectSequence() + readTransaction(0x0, 0x0BC12477)
        decoded = bitsFromWords(words(stream))[:len(stream)]
        self.assertEqual(decoded, stream)


class CompleteTest(unittest.TestCase):
    def testAnOldEndDoesNotCompleteANewCapture(self):
        old = "SwdCapture: end\nSwdCapture: begin\n"
        self.assertFalse(captureComplete(old))
        self.assertTrue(captureComplete(old + "SwdCapture: end\n"))


if __name__ == "__main__":
    unittest.main()
