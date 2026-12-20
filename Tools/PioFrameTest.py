#!/usr/bin/env python3
"""Unit tests for PioFrame.py (run: python3 Tools/PioFrameTest.py)."""

import dataclasses
import json
import random
import re
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrame import (
    MAX_WORDS,
    PROG_ADDR_BITS,
    LoadConfig,
    ProgramMeta,
    TYPE_DATA,
    TYPE_IRQ,
    TYPE_LOAD,
    buildDataFrame,
    buildFrame,
    buildIrqFrame,
    encodeClkDiv,
    frameToHex,
    loadMeta,
    parseResponses,
)

repo = Path(__file__).resolve().parent.parent


def spiCfg():
    return LoadConfig(clkDiv=4, inBase=2, outBase=0, outCount=1, sideBase=1, inShiftRight=False,
                      outShiftRight=False, autoPush=8, autoPull=8, pinsDirInit=3)


def spiMeta():
    return ProgramMeta(words=[0x6101, 0x5101], wrapBottom=0, wrapTop=1, sideSetCount=1)


class FrameTest(unittest.TestCase):
    def testJoinRxIsBit4OfTheShiftFlags(self):
        plain = buildFrame(spiMeta(), spiCfg())
        joined = buildFrame(spiMeta(), dataclasses.replace(spiCfg(), joinRx=True))
        shiftFlags = 4 + 13                      # after magic, type and length: configuration byte 13
        self.assertEqual(joined[shiftFlags], plain[shiftFlags] | 0x10)
        self.assertEqual([i for i in range(len(plain)) if plain[i] != joined[i]], [shiftFlags, len(plain) - 1])  # and the checksum

    def testExactBytes(self):
        expected = bytes([
            0xA5, 0x5A, 0x01, 0x02,                  # magic, type, length
            0x00, 0x01, 0x01,                        # wrap 0..1, side-set 1 bit
            0x04, 0x00, 0x00,                        # divider 4.0
            0x02, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00,  # in/out/outCount/set/setCount/side/jmp
            0x0C, 0x08, 0x08,                        # autopush+autopull (bits 2,3), thresholds 8
            0x00, 0x00, 0x00, 0x00,                  # pinsOutInit
            0x03, 0x00, 0x00, 0x00,                  # pinsDirInit
            0x00,                                    # status
            0x00,                                    # padOeInvert
            0x00,                                    # CRC: not reflected, no feed
            *([0] * 16),                             # crcPoly, crcInit, crcXorOut, crcResidue
            0x01, 0x61, 0x01, 0x51,                  # words 0x6101, 0x5101, little endian
        ])
        frame = buildFrame(spiMeta(), spiCfg())
        self.assertEqual(frame[:-1], expected)
        self.assertEqual(sum(frame[2:]) % 256, 0)

    def testChecksumAlwaysBalances(self):
        rng = random.Random(7)
        for _ in range(200):
            words = [rng.randrange(65536) for _ in range(rng.randint(1, 32))]
            meta = ProgramMeta(words, rng.randrange(32), rng.randrange(32), rng.randint(0, 5),
                               bool(rng.getrandbits(1)), bool(rng.getrandbits(1)))
            cfg = LoadConfig(clkDiv=rng.uniform(1, 5000), inBase=rng.randrange(32),
                             pinsOutInit=rng.getrandbits(32), pinsDirInit=rng.getrandbits(32),
                             autoPush=rng.randint(0, 32), autoPull=rng.randint(0, 32),
                             statusN=rng.randrange(16), padOeInvert=rng.randrange(256))
            frame = buildFrame(meta, cfg)
            self.assertEqual(sum(frame[2:]) % 256, 0)
            self.assertEqual(len(frame), 2 + 2 + 43 + 2 * len(words) + 1)

    def testClkDiv(self):
        self.assertEqual(encodeClkDiv(4), (4, 0))
        self.assertEqual(encodeClkDiv(29 + 76 / 256), (29, 76))
        self.assertEqual(encodeClkDiv(2.9999), (3, 0))      # fraction rounds up into the integer part
        self.assertEqual(encodeClkDiv(65535.5), (65535, 128))

    def testThreshold32IsZero(self):
        cfg = LoadConfig(autoPush=32, autoPull=32)
        frame = buildFrame(ProgramMeta([0]), cfg)
        self.assertEqual(frame[4 + 13], 0x0F)                 # shift flags: right, right, push, pull
        self.assertEqual(frame[4 + 14], 0)
        self.assertEqual(frame[4 + 15], 0)

    def testRejectsBadInput(self):
        good = LoadConfig()
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([]), good)
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([0] * 33), good)
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([0], origin=4), good)
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([0x10000]), good)
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([0]), LoadConfig(clkDiv=0.5))
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([0]), LoadConfig(inBase=32))
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([0]), LoadConfig(autoPull=33))
        with self.assertRaises(ValueError): buildFrame(ProgramMeta([0], sideSetCount=6), good)

    def testHexText(self):
        self.assertEqual(frameToHex(bytes([0xA5, 0x05])), "a5\n05\n")


def ack(status):
    body = bytes([0x81, 0x01, status])
    return bytes([0xA5, 0x5A]) + body + bytes([(-sum(body)) & 0xFF])


def rxData(words):
    body = bytes([0x82, len(words)]) + b"".join(w.to_bytes(4, "little") for w in words)
    return bytes([0xA5, 0x5A]) + body + bytes([(-sum(body)) & 0xFF])


class CrcConfigTest(unittest.TestCase):
    def header(self, **settings):
        frame = buildFrame(ProgramMeta([0]), LoadConfig(**settings))
        return frame[4:4 + 43]

    def testTheCrcBytesFollowThe26SettingsInTheEnginesDomain(self):
        header = self.header(crcWidth=16, crcReflected=True, crcFeedIn=True, crcFeedOut=False, crcPoly=0xA001, crcInit=0xFFFF, crcXorOut=0xFFFF, crcResidue=0xB001)
        self.assertEqual(header[26], (1 << 5) | (1 << 6))                                   # reflected, feedIn
        self.assertEqual(header[27:31], (0x80050000).to_bytes(4, "little"))                 # the numbers are bit-reversed (reflected) and left-aligned
        self.assertEqual(header[31:35], (0xFFFF0000).to_bytes(4, "little"))
        self.assertEqual(header[35:39], (0xFFFF0000).to_bytes(4, "little"))
        self.assertEqual(header[39:43], (0x800D0000).to_bytes(4, "little"))

    def testAnMsbFirstCrcIsShiftedUpByItsWidth(self):
        header = self.header(crcWidth=16, crcPoly=0x1021, crcFeedIn=True)
        self.assertEqual(header[26], 1 << 6)
        self.assertEqual(header[27:31], (0x10210000).to_bytes(4, "little"))
        header = self.header(crcWidth=5, crcPoly=0x05, crcInit=0x1F)
        self.assertEqual(header[27:31], (0x28000000).to_bytes(4, "little"))
        self.assertEqual(header[31:35], (0xF8000000).to_bytes(4, "little"))

    def testFeedOutIsBit7(self):
        self.assertEqual(self.header(crcWidth=5, crcFeedOut=True)[26], 1 << 7)

    def testStatusSelIsTwoBitsSplitAcrossByte24(self):
        for sel, byte in ((0, 0), (1, 1), (2, 1 << 5)):
            self.assertEqual(self.header(statusSel=sel, statusN=0)[24], byte)
        self.assertEqual(self.header(statusSel=2, statusN=5)[24], (5 << 1) | (1 << 5))

    def testLimits(self):
        for bad in (dict(crcWidth=0), dict(crcWidth=33), dict(crcWidth=16, crcPoly=1 << 16), dict(crcWidth=5, crcInit=0x20), dict(crcResidue=-1), dict(statusSel=3)):
            with self.assertRaises(ValueError):
                buildFrame(ProgramMeta([0]), LoadConfig(**bad))


class IrqFrameTest(unittest.TestCase):
    def testExactBytes(self):
        self.assertEqual(buildIrqFrame(0x01), bytes([0xA5, 0x5A, 0x03, 0x01, 0x01, 0, 0, 0, 0xFB]))
        self.assertEqual(buildIrqFrame(0x81, engine=1)[2:5], bytes([0x13, 0x01, 0x81]))
        self.assertEqual(sum(buildIrqFrame(0xFF, 1)[2:]) % 256, 0)

    def testLimits(self):
        with self.assertRaises(ValueError): buildIrqFrame(0x100)
        with self.assertRaises(ValueError): buildIrqFrame(-1)

    def testTheTypesAreTheSameInSystemVerilogAndPython(self):
        pkg = (repo / "src/Interfaces/HostProtocolPkg.sv").read_text()
        for name, value in (("TYPE_LOAD", TYPE_LOAD), ("TYPE_DATA", TYPE_DATA), ("TYPE_IRQ", TYPE_IRQ)):
            self.assertEqual(int(re.search(name + r"\s*=\s*8'h([0-9A-Fa-f]+)", pkg).group(1), 16), value, name)


class ProgramSizeTest(unittest.TestCase):
    def testTheWidthIsTheSameInSystemVerilogRustAndPython(self):
        sv = int(re.search(r"PROG_ADDR_BITS\s*=\s*(\d+)", (repo / "src/Interfaces/PioIsaPkg.sv").read_text()).group(1))
        rust = int(re.search(r"const PROG_ADDR_BITS: usize = (\d+)", (repo / "Tools/PioToHex/src/main.rs").read_text()).group(1))
        self.assertEqual((sv, rust), (PROG_ADDR_BITS, PROG_ADDR_BITS))
        self.assertEqual(MAX_WORDS, 1 << PROG_ADDR_BITS)

    def testRelativeJumpsIsBit5OfTheSideSetByte(self):
        absolute = buildFrame(spiMeta(), spiCfg())
        meta = spiMeta()
        meta.relativeJumps = True
        relative = buildFrame(meta, spiCfg())
        self.assertEqual(absolute[4 + 2] | 0x20, relative[4 + 2])
        self.assertEqual(absolute[:4 + 2] + absolute[4 + 3:-1], relative[:4 + 2] + relative[4 + 3:-1])     # nothing else differs but the checksum

    def testALongProgramNeedsRelativeJumps(self):
        words = [0x0000] * 40
        with self.assertRaises(ValueError):
            buildFrame(ProgramMeta(words=words, wrapTop=39), spiCfg())
        frame = buildFrame(ProgramMeta(words=words, wrapTop=39, relativeJumps=True), spiCfg())
        self.assertEqual(frame[3], 40)
        self.assertEqual(len(frame), 2 + 2 + 43 + 80 + 1)

    def testTheWholeMemoryAndNoMore(self):
        buildFrame(ProgramMeta(words=[0] * MAX_WORDS, wrapTop=MAX_WORDS - 1, relativeJumps=True), spiCfg())
        with self.assertRaises(ValueError):
            buildFrame(ProgramMeta(words=[0] * (MAX_WORDS + 1), relativeJumps=True), spiCfg())
        with self.assertRaises(ValueError):
            buildFrame(ProgramMeta(words=[0, 0], wrapTop=MAX_WORDS), spiCfg())         # a wrap point past the end of the memory

    def testTheAssemblersJsonCarriesTheMode(self):
        with tempfile.TemporaryDirectory() as tmp:
            for relative in (False, True):
                prefix = str(Path(tmp) / f"P{int(relative)}")
                Path(prefix + ".hex").write_text("0000\n0001\n")
                info = {"name": "p", "words": 2, "origin": -1, "wrapBottom": 0, "wrapTop": 1, "sideSetCount": 0,
                        "sideSetOpt": False, "sideSetPindirs": False, "relativeJumps": relative}
                if not relative:
                    del info["relativeJumps"]            # an older .json: absolute
                Path(prefix + ".json").write_text(json.dumps(info))
                self.assertEqual(loadMeta(prefix).relativeJumps, relative)


class DataFrameTest(unittest.TestCase):
    def testExactBytes(self):
        frame = buildDataFrame([0xA5000000, 0x3C000000])
        self.assertEqual(frame, bytes([0xA5, 0x5A, 0x02, 0x02, 0, 0, 0, 0xA5, 0, 0, 0, 0x3C, 0x1B]))
        self.assertEqual(sum(frame[2:]) % 256, 0)

    def testLimits(self):
        buildDataFrame([0] * 64)
        with self.assertRaises(ValueError): buildDataFrame([])
        with self.assertRaises(ValueError): buildDataFrame([0] * 65)
        with self.assertRaises(ValueError): buildDataFrame([1 << 32])


class EngineTest(unittest.TestCase):
    def testEngine1AddsTenToTheTypeAndNothingElseChanges(self):
        a, b = buildDataFrame([1, 2], 0), buildDataFrame([1, 2], 1)
        self.assertEqual((a[2], b[2]), (0x02, 0x12))
        self.assertEqual(a[3:-1], b[3:-1])
        self.assertEqual(sum(b[2:]) % 256, 0)
        self.assertEqual(buildDataFrame([1, 2]), a)                   # engine 0 is the default and unchanged

    def testLoadFrameForEngine1(self):
        meta = ProgramMeta([0xA0C7])
        self.assertEqual((buildFrame(meta, LoadConfig())[2], buildFrame(meta, LoadConfig(), 1)[2]), (0x01, 0x11))
        self.assertEqual(sum(buildFrame(meta, LoadConfig(), 1)[2:]) % 256, 0)

    def testBadEngine(self):
        with self.assertRaises(ValueError): buildDataFrame([1], 2)

    def testResponsesFromEngine1(self):
        body = bytes([0x91, 1, 3])
        ackFrame = bytes([0xA5, 0x5A]) + body + bytes([(-sum(body)) & 0xFF])
        body = bytes([0x92, 1]) + (0xDEADBEEF).to_bytes(4, "little")
        dataFrame = bytes([0xA5, 0x5A]) + body + bytes([(-sum(body)) & 0xFF])
        frames, rest = parseResponses(ackFrame + dataFrame)
        self.assertEqual((frames, rest), ([(0x91, [3]), (0x92, [0xDEADBEEF])], b""))


class ParseTest(unittest.TestCase):
    def testAckAndData(self):
        frames, rest = parseResponses(ack(0) + rxData([0x11223344, 5]) + ack(6))
        self.assertEqual(frames, [(0x81, [0]), (0x82, [0x11223344, 5]), (0x81, [6])])
        self.assertEqual(rest, b"")

    def testSplitAcrossReads(self):
        data = rxData([1, 2, 3])
        frames, rest = parseResponses(data[:7])
        self.assertEqual((frames, rest), ([], data[:7]))
        frames, rest = parseResponses(rest + data[7:])
        self.assertEqual(frames, [(0x82, [1, 2, 3])])

    def testNoiseAndBadChecksumAreSkipped(self):
        bad = bytearray(ack(0));  bad[-1] ^= 1
        frames, _ = parseResponses(b"\x00\xA5\xFF" + bytes(bad) + ack(3))
        self.assertEqual(frames, [(0x81, [3])])

    def testMagicHalfAtEndIsKept(self):
        frames, rest = parseResponses(ack(0) + b"\xA5")
        self.assertEqual((frames, rest), ([(0x81, [0])], b"\xA5"))

    def testBadLengthIsNotAFrame(self):
        body = bytes([0x82, 65]) + bytes(260)
        raw = bytes([0xA5, 0x5A]) + body + bytes([(-sum(body)) & 0xFF])
        self.assertEqual(parseResponses(raw + ack(1))[0], [(0x81, [1])])


if __name__ == "__main__":
    unittest.main()
