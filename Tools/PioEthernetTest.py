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
    MAX_STORED_BYTES,
    RECORD_WORDS,
    EthernetError,
    RecordDecoder,
    badFcs,
    crcGood,
    decodeRecord,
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
    receiveFrames,
    rxRecord,
    sendFrame,
    simFrames,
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
            self.assertEqual(fcsOk(parseLine(sent)), fcsOk(frame))

    def testParseLineRefusesABadStart(self):
        with self.assertRaises(EthernetError):
            parseLine(nibbles(bytes.fromhex("55555555555555d4") + b"x"))
        with self.assertRaises(EthernetError):
            parseLine([5, 5, 5])

    def testTheLargestFrameFillsTheChipsTxFifo(self):
        words = macWords(withFcs(bytes(MAX_FRAME_BYTES - 4)))
        self.assertEqual(len(words), 64)
        self.assertEqual(MAX_FRAME_BYTES, 244)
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

    def testSimFramesEndInDifferentPlacesOfAWord(self):
        frames = simFrames()
        self.assertEqual([len(f) for f in frames], [25, 64, 101, 244, 70])
        self.assertEqual([len(nibbles(f)) % 8 for f in frames], [2, 0, 2, 0, 4])
        self.assertEqual([fcsOk(f) for f in frames], [True, True, True, True, False])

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
        decoder, frames = RecordDecoder(), []
        for word in words:
            frames += decoder.feed(word)
        self.assertEqual(decoder.words, [])
        return frames

    def testCrcGoodIsTheFcsCheck(self):
        for frame in simFrames():
            self.assertEqual(crcGood(nibbles(frame)), fcsOk(frame))
        self.assertFalse(crcGood(nibbles(badFcs(simFrames()[0]))))

    def testARecordOfThreeNibbles(self):
        record = rxRecord([1, 2, 3])
        self.assertEqual(len(record), RECORD_WORDS)
        self.assertEqual(record[0], 0x321 << 20)                   # at the top of the word, the first lowest
        self.assertEqual(record[1:63], [0] * 62)
        self.assertEqual(record[63], (7 - 3) | 62 << 4)            # 3 nibbles in the last word, 62 words of padding, FCS bad

    def testAFullWordHasTheFirstNibbleInBits3To0(self):
        record = rxRecord(list(range(1, 9)))
        self.assertEqual(record[0], 0x87654321)
        self.assertEqual(record[63] & 0x3FF, 7 | 62 << 4)          # ended with the word

    def testEveryLengthComesBack(self):
        for count in list(range(0, 20)) + [500, 503, 504, 505, 600]:
            nibbleList = [(3 * i + 1) & 0xF for i in range(count)]
            got = self.decode(rxRecord(nibbleList))[0]
            if count <= 504:
                self.assertEqual((got.nibbles, got.cut), (nibbleList, False), count)
            else:
                self.assertEqual((got.nibbles, got.cut), (nibbleList[:504], True), count)
                self.assertEqual(rxRecord(nibbleList)[63] & 0x3FF, 15)

    def testTheFcsIsCheckedWhenTheFrameIsCut(self):
        body = bytes(range(256)) + bytes(44)                          # 304 bytes with the FCS: more than our TX FIFO, as from a network
        long = body + fcs(body)
        got = self.decode(rxRecord(nibbles(long)))[0]
        self.assertTrue(got.cut and got.fcsGood)
        self.assertEqual(got.data(), long[:MAX_STORED_BYTES])
        self.assertFalse(self.decode(rxRecord(nibbles(badFcs(long))))[0].fcsGood)

    def testSeveralFramesInOneStream(self):
        frames = [nibbles(f) for f in simFrames()]
        got = self.decode(rxRecord(frames[0]) + rxRecord(frames[1]) + rxRecord(frames[4]))
        self.assertEqual([g.nibbles for g in got], [frames[0], frames[1], frames[4]])
        self.assertEqual([g.fcsGood for g in got], [True, True, False])

    def testBadRecordsAreRefused(self):
        good = rxRecord([1, 2, 3])
        for broken in (good[:-1] + [good[-1] | 1 << 11],              # status bits 31:11
                       good[:-1] + [good[-1] & ~0xF | 9],              # bits 3:0 neither 0-7 nor 15
                       good[:5] + [1] + good[6:],                      # a padding word not zero
                       [good[0] | 1] + good[1:],                       # bits below the last nibbles
                       good[:-1] + [15 | 3 << 4]):                     # cut with padding
            with self.assertRaises(EthernetError):
                decodeRecord(broken)
        with self.assertRaises(EthernetError):
            frameBytes([1, 2, 3])

    def testReceivedFramesComeBackWithTheirFcs(self):
        frame = simFrames()[1]
        link = FakeLink(rxRecord(nibbles(frame)))
        got = receiveFrames(link, 1)
        self.assertEqual(link.readEngines, {1})
        self.assertEqual(got[0].data(), frame)
        self.assertTrue(got[0].fcsGood and not got[0].cut)

    def testLoopbackComparesEachFrameWithWhatCameBack(self):
        frames = loopbackFrames(8)
        self.assertEqual(sorted({len(f) for f in frames}), [26, 47, 64, 65, 101, 128, 200, 244])
        self.assertTrue(all(fcsOk(f) for f in frames))
        good = FakeLink([w for f in frames for w in rxRecord(nibbles(f))])
        self.assertEqual(loopback(good, frames), [])
        damaged = bytearray(frames[1])
        damaged[20] ^= 1
        crcBad = rxRecord(nibbles(frames[2]))
        crcBad[-1] &= ~(1 << 10)                                       # the bytes as sent, but the engine's CRC check failed
        bad = FakeLink(rxRecord(nibbles(frames[0])) + rxRecord(nibbles(bytes(damaged))) + crcBad
                       + [w for f in frames[3:] for w in rxRecord(nibbles(f))])
        problems = loopback(bad, frames)
        self.assertEqual(len(problems), 2)
        self.assertIn("frame 1: sent", problems[0])
        self.assertEqual(problems[1], "frame 2: bad FCS")

    def testZlibResidue(self):
        frame = ethernetFrame(b"x" * 100)
        self.assertEqual(zlib.crc32(frame), 0x2144DF1C)


if __name__ == "__main__":
    unittest.main()
