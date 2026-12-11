#!/usr/bin/env python3
"""Unit tests for PioEthernet.py (run: python3 Tools/PioEthernetTest.py)."""

import sys
import tempfile
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrame import MAX_DATA_WORDS, parseDataFrame
from PioEthernet import (
    GO_LOAD_ARGS,
    MAC_TX_LOAD_ARGS,
    MAX_FRAME_BYTES,
    EthernetError,
    dataFrames,
    ethernetFrame,
    fcs,
    fcsOk,
    goFrame,
    lineBytes,
    macWords,
    nibbles,
    parseLine,
    sendFrame,
    simFrames,
    withFcs,
    writeScript,
)


class FakeLink:
    def __init__(self):
        self.frames, self.engines = [], []

    def send(self, frame):
        self.frames.append(frame)

    def expectAck(self, timeout=1.0, engine=0):
        self.engines.append(engine)
        return 0


class PioEthernetTest(unittest.TestCase):
    def testFcsOfAKnownFrame(self):
        # CRC-32 check value: "123456789" -> CBF43926, sent least significant byte first
        self.assertEqual(fcs(b"123456789"), bytes.fromhex("2639f4cb"))
        self.assertTrue(fcsOk(b"123456789" + fcs(b"123456789")))
        self.assertFalse(fcsOk(b"123456780" + fcs(b"123456789")))

    def testAShortPayloadIsPaddedToTheMinimumFrame(self):
        frame = ethernetFrame(b"hi")
        self.assertEqual(len(frame), 64)
        self.assertEqual(frame[:6], bytes([0xFF] * 6))
        self.assertEqual(frame[12:14], bytes.fromhex("88b5"))
        self.assertEqual(frame[14:16], b"hi")
        self.assertEqual(frame[16:60], bytes(44))
        self.assertTrue(fcsOk(frame))

    def testLineBytesStartWithThePreambleAndSfd(self):
        line = lineBytes(b"\x12\x34")
        self.assertEqual(line, bytes.fromhex("55555555555555d51234"))

    def testNibblesGoLowFirst(self):
        self.assertEqual(nibbles(bytes([0xD5, 0x12])), [0x5, 0xD, 0x2, 0x1])

    def testMacWordsHaveTheNibbleCountThenTheBytesLittleEndian(self):
        frame = bytes([0x01, 0x02, 0x03])          # 8 + 3 = 11 line bytes: 22 nibbles, 3 words with one padding byte
        words = macWords(frame)
        self.assertEqual(words[0], 21)
        self.assertEqual(words[1:], [0x55555555, 0xD5555555, 0x00030201])

    def testTheWordsGiveBackTheNibblesInLineOrder(self):
        # what the engine does: out 4 bits at a time from each word, shift right, for header + 1 nibbles
        for frame in simFrames():
            words = macWords(frame)
            sent = [(w >> (4 * k)) & 0xF for w in words[1:] for k in range(8)][:words[0] + 1]
            self.assertEqual(sent, nibbles(lineBytes(frame)))
            self.assertEqual(parseLine(sent), frame)
            self.assertTrue(fcsOk(parseLine(sent)))

    def testParseLineRefusesABadStart(self):
        with self.assertRaises(EthernetError):
            parseLine(nibbles(bytes.fromhex("55555555555555d4") + b"x"))
        with self.assertRaises(EthernetError):
            parseLine([5, 5, 5])

    def testTheLargestFrameFillsTheFifo(self):
        words = macWords(withFcs(bytes(MAX_FRAME_BYTES - 4)))
        self.assertEqual(len(words), 512)
        self.assertGreaterEqual(MAX_FRAME_BYTES, 1518)
        with self.assertRaises(EthernetError):
            withFcs(bytes(MAX_FRAME_BYTES - 3))

    def testDataFramesSplitAt64WordsForEngine0(self):
        words = list(range(130))
        frames = dataFrames(words)
        self.assertEqual([len(parseDataFrame(f)) for f in frames], [MAX_DATA_WORDS, MAX_DATA_WORDS, 2])
        self.assertEqual([w for f in frames for w in parseDataFrame(f)], words)
        self.assertEqual({f[2] for f in frames}, {0x02})

    def testGoIsOneWordForEngine1(self):
        self.assertEqual(goFrame()[2], 0x12)
        self.assertEqual(parseDataFrame(goFrame()), [0])

    def testSendPushesTheWordsThenTheGo(self):
        link = FakeLink()
        frame = simFrames()[1]
        sendFrame(link, frame)
        self.assertEqual(link.engines, [0, 0, 1])
        self.assertEqual([w for f in link.frames[:-1] for w in parseDataFrame(f)], macWords(frame))
        self.assertEqual(link.frames[-1], goFrame())

    def testSimFramesCoverAShortAndALongOddFrame(self):
        short, long = simFrames()
        self.assertEqual(len(short), 64)
        self.assertEqual(len(long) % 2, 1)
        self.assertGreater(len(macWords(long)), MAX_DATA_WORDS)
        self.assertNotEqual(len(lineBytes(long)) % 4, 0)

    def testScriptFilesMatchTheFrames(self):
        with tempfile.TemporaryDirectory() as tmp:
            prefix = f"{tmp}/Eth_"
            count = writeScript(prefix)
            lines = Path(f"{prefix}frames.txt").read_text().split("\n")[:-1]
            self.assertEqual(sum(int(line.split()[0]) for line in lines), count)
            k = 0
            for line, frame in zip(lines, simFrames()):
                chunks, digits = line.split()
                words = []
                for _ in range(int(chunks)):
                    words += parseDataFrame(bytes(int(b, 16) for b in Path(f"{prefix}{k}.hex").read_text().split()))
                    k += 1
                self.assertEqual(words, macWords(frame))
                self.assertEqual([int(d, 16) for d in digits], nibbles(lineBytes(frame)))
            go = bytes(int(b, 16) for b in Path(f"{prefix}go.hex").read_text().split())
            self.assertEqual(go, goFrame())

    def testMakefileUsesTheSameLoadSettings(self):
        makefile = (Path(__file__).resolve().parent.parent / "Makefile").read_text()
        for name, expected in (("ethMacTXLoadArgs", MAC_TX_LOAD_ARGS), ("ethTXGoLoadArgs", GO_LOAD_ARGS)):
            line = next(l for l in makefile.splitlines() if l.split(":=")[0].strip() == name)
            self.assertEqual(line.split(":=", 1)[1].split(), expected.split(), name)

    def testZlibResidue(self):
        frame = ethernetFrame(b"x" * 100)
        self.assertEqual(zlib.crc32(frame), 0x2144DF1C)


if __name__ == "__main__":
    unittest.main()
