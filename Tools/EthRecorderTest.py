#!/usr/bin/env python3
"""Tests of EthRecorder.py: synthetic recordings (a Manchester line, the RMII of the same frame) made into the
recorder's words and decoded back, and the load arguments against the Makefile."""

import random
import unittest
from pathlib import Path

import EthRecorder as rec
from PioEthernet import ethernetFrame, lineBytes

FRAME = ethernetFrame(b"EthRecorder test frame")
IDLE_WIRES = 0b11                            # both wires of an idle pair above the threshold: PairInput holds


def bitsOf(data):
    return [b >> k & 1 for b in data for k in range(8)]


def manchester(data, half=6, idle=36):
    """The line level, one entry per clock, for the bytes: each bit's first half the complement, then the bit; then the
    start of idle (high for `idle` clocks from the edge that starts it)."""
    out = []
    for bit in bitsOf(data):
        out += [1 - bit] * half + [bit] * half
    if out[-1] == 0:
        out += [1] * idle
    else:
        out += [1] * (idle - half)
    return out


def withWires(samples, start, levels, plusName, minusName, idleAfter=True):
    """Writes a pair's wires into samples from clock `start`: plus = level, minus = its complement."""
    for i, level in enumerate(levels):
        s = samples[start + i] & ~(1 << rec.BIT[plusName] | 1 << rec.BIT[minusName])
        samples[start + i] = s | level << rec.BIT[plusName] | (1 - level) << rec.BIT[minusName]
    if idleAfter:
        for t in range(start + len(levels), len(samples)):
            samples[t] |= 1 << rec.BIT[plusName] | 1 << rec.BIT[minusName]


def dibits(data):
    bits = bitsOf(data)
    return [(bits[i], bits[i + 1]) for i in range(0, len(bits), 2)]


def withRmiiTX(samples, start, data):
    for i, (b0, b1) in enumerate(dibits(data)):
        for t in range(start + i * rec.DIBIT_CLOCKS, start + (i + 1) * rec.DIBIT_CLOCKS):
            samples[t] |= 1 << rec.BIT["TX_EN"] | b0 << rec.BIT["TXD0"] | b1 << rec.BIT["TXD1"]


def withRmiiRX(samples, start, data, toggleNibbles=0, lead=37):
    """CRS_DV with RXD = 00 for `lead` clocks, then the dibits; CRS_DV toggles for the last nibbles."""
    for t in range(start, start + lead):
        samples[t] |= 1 << rec.BIT["CRS_DV"]
    d = dibits(data)
    toggleFrom = len(d) - 2 * toggleNibbles
    for i, (b0, b1) in enumerate(d):
        crs = 1 if i < toggleFrom else (i - toggleFrom) % 2
        t0 = start + lead + i * rec.DIBIT_CLOCKS
        for t in range(t0, t0 + rec.DIBIT_CLOCKS):
            samples[t] |= crs << rec.BIT["CRS_DV"] | b0 << rec.BIT["RXD0"] | b1 << rec.BIT["RXD1"]


def recording(samples, triggerClock=0):
    """The engine's words for these samples, with the trigger at the word that starts at triggerClock."""
    words = rec.encode(samples)
    clock, trigger = 0, 0
    for n, w in enumerate(words):
        if clock == triggerClock:
            trigger = n
        clock += w & 0x3F
    return rec.streamOf(words, trigger)


class RecordingTest(unittest.TestCase):
    def frameSamples(self):
        line = manchester(lineBytes(FRAME))
        samples = [IDLE_WIRES << rec.BIT["TXminus"] | IDLE_WIRES << rec.BIT["RXminus"]] * (len(line) * 2 + 4000)
        samples = list(samples)
        withRmiiTX(samples, 500, lineBytes(FRAME))
        withWires(samples, 700, line, "TXplus", "TXminus")
        rxStart = 700 + len(line) + 300
        withWires(samples, rxStart, line, "RXplus", "RXminus")
        withRmiiRX(samples, rxStart + 400, lineBytes(FRAME)[3:], toggleNibbles=3)
        return samples

    def testEveryChannelGetsTheFrame(self):
        header, words16 = rec.parseStream(recording(self.frameSamples(), 500))
        channels, _ = rec.decode(header, words16)
        for name in ("line TX", "line RX", "RMII TX", "RMII RX"):
            self.assertEqual([data for _, data in channels[name]], [FRAME], name)
        self.assertEqual(channels["RMII TX"][0][0], 7 * 4 * rec.DIBIT_CLOCKS + rec.DIBIT_CLOCKS // 2)   # the SFD's first dibit
        self.assertEqual(rec.checkDirection(channels, "tx"), [])
        self.assertEqual(rec.checkDirection(channels, "rx"), [])

    def testNoiseOnOneWireChangesNothing(self):
        samples = self.frameSamples()
        rng = random.Random(1)
        for t in rng.sample(range(len(samples)), 300):           # one wire flips for a clock, here and there
            samples[t] ^= 1 << rec.BIT["TXplus"]
        header, words16 = rec.parseStream(recording(samples))
        channels, _ = rec.decode(header, words16)
        self.assertEqual([data for _, data in channels["line TX"]], [FRAME])

    def testLongRunsAndTheStream(self):
        samples = [5] * 200 + [6] * 3
        words = rec.encode(samples)
        self.assertEqual(words, [5 << 6 | 63] * 3 + [5 << 6 | 11, 6 << 6 | 3])
        stream = rec.streamOf(words, 2, 11, 5)
        self.assertEqual(len(stream), rec.streamWords32(len(words)))
        header, back = rec.parseStream(stream)
        self.assertEqual(back, words)
        self.assertEqual((header["trigger"], header["depthLog2"], header["wrapped"], header["firedRX"]),
                         (2, 11, True, True))
        self.assertEqual(rec.expand(back, 1)[1], 63)

    def testBadStreams(self):
        with self.assertRaises(rec.RecordingError):
            rec.parseStream([0x12345678, 0])
        with self.assertRaises(rec.RecordingError):
            rec.parseStream(rec.streamOf([1, 2, 3])[:2])

    def testBadFcsIsReported(self):
        bad = FRAME[:-1] + bytes([FRAME[-1] ^ 1])
        line = manchester(lineBytes(bad))
        samples = [0] * (len(line) + 2000)
        withRmiiTX(samples, 100, lineBytes(bad))
        withWires(samples, 300, line, "TXplus", "TXminus")
        header, words16 = rec.parseStream(recording(samples))
        channels, _ = rec.decode(header, words16)
        self.assertTrue(any("FCS is bad" in p for p in rec.checkDirection(channels, "tx")))

    def testVcd(self):
        path = Path(__file__).resolve().parent.parent / "Build" / "EthRecorderTest.vcd"
        path.parent.mkdir(exist_ok=True)
        rec.writeVcd(path, rec.encode([0, 0, 1 << rec.BIT["TX_EN"], 0]))
        text = path.read_text()
        self.assertIn("$var wire 1 & TX_EN $end", text)
        self.assertIn("#16667\n1&", text)

    def transmitRecording(self, line):
        samples = [IDLE_WIRES << rec.BIT["TXminus"]] * (len(line) + 2000)
        samples = list(samples)
        withRmiiTX(samples, 100, lineBytes(FRAME))
        withWires(samples, 300, line, "TXplus", "TXminus")
        return rec.parseStream(recording(samples, 100))

    def testCompareTransmit(self):
        reference = self.transmitRecording(manchester(lineBytes(FRAME)))
        problems, notes = rec.compareTransmit(reference, reference)
        self.assertEqual(problems, [])
        self.assertTrue(any("start of idle: recording 300 ns, ours 300 ns" in n for n in notes), notes)
        # the faults the comparison is there to catch
        inverted = self.transmitRecording([1 - level for level in manchester(lineBytes(FRAME))])
        slow = self.transmitRecording(manchester(lineBytes(FRAME), half=7))
        shortIdle = self.transmitRecording(manchester(lineBytes(FRAME), idle=24))
        self.assertTrue(rec.compareTransmit(reference, inverted)[0])
        self.assertTrue(any("not 12 clocks" in p for p in rec.compareTransmit(reference, slow)[0]))
        self.assertTrue(any("start of idle" in p for p in rec.compareTransmit(reference, shortIdle)[0]))

    def testMakefileLoadArgs(self):
        makefile = (Path(__file__).resolve().parent.parent / "Makefile").read_text().splitlines()
        line = next(l for l in makefile if l.split(":=")[0].strip() == "ethRecReadLoadArgs")
        self.assertEqual(line.split(":=", 1)[1].split(), rec.REC_READ_LOAD_ARGS.split())


if __name__ == "__main__":
    unittest.main()
