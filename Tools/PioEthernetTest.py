#!/usr/bin/env python3
"""Unit tests for PioEthernet.py (run: python3 Tools/PioEthernetTest.py)."""

import sys
import tempfile
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrame import MAX_DATA_WORDS, buildIrqFrame, parseDataFrame
from PioEthernet import (
    MAC_RX_LOAD_ARGS,
    MAC_TX_LOAD_ARGS,
    MAX_FRAME_BYTES,
    EthernetError,
    dataFrames,
    ethernetFrame,
    fcs,
    fcsOk,
    frameBytes,
    goFrame,
    lineBytes,
    macWords,
    nibbles,
    loopback,
    loopbackFrames,
    parseLine,
    RxDecoder,
    receiveFrames,
    rxWords,
    sendFrame,
    simFrames,
    wordNibbles,
    withFcs,
    writeScript,
)


class FakeLink:
    def __init__(self, words=()):
        self.frames, self.engines, self.words, self.readEngines = [], [], list(words), set()

    def readWords(self, count, timeout=1.0, engine=0):
        self.readEngines.add(engine)
        taken, self.words = self.words[:count], self.words[count:]
        assert len(taken) == count
        return taken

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

    def testGoSetsIrqFlag0AndEngine0AcknowledgesIt(self):
        self.assertEqual(goFrame(), buildIrqFrame(0x01, engine=0))
        self.assertEqual(goFrame()[2:5], bytes([0x03, 0x01, 0x01]))

    def testSendPushesTheWordsThenTheGo(self):
        link = FakeLink()
        frame = simFrames()[1]
        sendFrame(link, frame)
        self.assertEqual(link.engines, [0] * (len(dataFrames(macWords(frame))) + 1))   # the data frames, then the go
        self.assertEqual([w for f in link.frames[:-1] for w in parseDataFrame(f)], macWords(frame))
        self.assertEqual(link.frames[-1], goFrame())

    def testSimFramesFitTheChipsReceiveFifoAndEndInTheMiddleOfAWord(self):
        short, long = simFrames()
        self.assertEqual((len(short), len(long)), (25, 38))               # not padded to 64: the chip's 16-word receive FIFO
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
        for name, expected in (("ethMacTXLoadArgs", MAC_TX_LOAD_ARGS), ("ethMacRXLoadArgs", MAC_RX_LOAD_ARGS)):
            line = next(l for l in makefile.splitlines() if l.split(":=")[0].strip() == name)
            self.assertEqual(line.split(":=", 1)[1].split(), expected.split(), name)

    def decode(self, words):
        decoder, frames = RxDecoder(), []
        for word in words:
            frames += decoder.feed(word)
        self.assertEqual(decoder.nibbles, [])
        return frames

    def testRxWordsOfThreeNibbles(self):
        # samples 11 12 13 and the end 03 (RXD left at the last nibble), shifted in from the top
        word = rxWords([1, 2, 3])
        self.assertEqual(word, [0x03 << 27 | 0x13 << 22 | 0x12 << 17 | 0x11 << 12])
        self.assertEqual(wordNibbles(word[0]), ([1, 2, 3], True))

    def testAFullWordHasSixNibblesInBits31To2(self):
        words = rxWords(list(range(1, 8)))
        self.assertEqual(len(words), 2)
        self.assertEqual(words[0] & 3, 0)
        self.assertEqual(wordNibbles(words[0]), ([1, 2, 3, 4, 5, 6], False))
        self.assertEqual(wordNibbles(words[1]), ([7], True))

    def testEveryLengthComesBack(self):
        # the end sample alone in a word (a multiple of 6 nibbles), as the sixth sample (5 more), and between
        for count in range(0, 20):
            nibbleList = [(3 * i + 1) & 0xF for i in range(count)]
            self.assertEqual(self.decode(rxWords(nibbleList)), [nibbleList], count)
        self.assertEqual(len(rxWords([1] * 6)), 2)
        self.assertEqual(len(rxWords([1] * 5)), 1)

    def testSeveralFramesInOneStream(self):
        frames = [nibbles(f) for f in simFrames()]
        self.assertEqual(self.decode(rxWords(frames[0]) + rxWords(frames[1]) + rxWords(frames[0])),
                         [frames[0], frames[1], frames[0]])

    def testTheLargestFrameFitsTheRxFifo(self):
        self.assertLessEqual(len(rxWords(nibbles(bytes(1518)))), 512)

    def testBadWordsAreRefused(self):
        with self.assertRaises(EthernetError):
            wordNibbles(0x80000000)                    # full, but samples without RX_DV
        with self.assertRaises(EthernetError):
            wordNibbles(0x03 << 27 | 1)                # bits below the last nibble
        with self.assertRaises(EthernetError):
            frameBytes([1, 2, 3])

    def testReceivedFramesComeBackWithTheirFcs(self):
        frame = simFrames()[1]
        link = FakeLink(rxWords(nibbles(frame)))
        got = receiveFrames(link, 1)
        self.assertEqual(link.readEngines, {1})
        self.assertEqual(frameBytes(got[0]), frame)
        self.assertTrue(fcsOk(frameBytes(got[0])))

    def testLoopbackComparesEachFrameWithWhatCameBack(self):
        frames = loopbackFrames(3)
        self.assertEqual(len({len(f) for f in frames}), 3)
        self.assertTrue(all(fcsOk(f) for f in frames))
        good = FakeLink([w for f in frames for w in rxWords(nibbles(f))])
        self.assertEqual(loopback(good, frames), [])
        self.assertEqual(good.engines, [0, 0, 0, 0, 0, 0])            # one data frame and the go for each
        damaged = bytearray(frames[1])
        damaged[20] ^= 1
        bad = FakeLink(rxWords(nibbles(frames[0])) + rxWords(nibbles(bytes(damaged))) + rxWords(nibbles(frames[2])[:-1]))
        problems = loopback(bad, frames)
        self.assertEqual(len(problems), 2)
        self.assertIn("frame 1: sent", problems[0])
        self.assertIn("frame 2:", problems[1])

    def testZlibResidue(self):
        frame = ethernetFrame(b"x" * 100)
        self.assertEqual(zlib.crc32(frame), 0x2144DF1C)


if __name__ == "__main__":
    unittest.main()
