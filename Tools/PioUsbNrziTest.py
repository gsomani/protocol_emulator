#!/usr/bin/env python3
"""Unit tests for PioUsbNrzi.py (run: python3 Tools/PioUsbNrziTest.py). The program itself is tested by PioUsbNrziTb in simulation."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import PioUsbNrzi as nrzi
from PioFrame import MAX_DATA_WORDS
from PioUsb import PID_ACK, PID_DATA0, PID_IN, SYNC_BITS, bitsOf, dataPacket, encode, handshake, pidByte, stuff, tokenPacket


class WordsTest(unittest.TestCase):
    def testAnAckIsSyncAndPid(self):
        words = nrzi.packetWords(handshake(PID_ACK), gapBits=3)
        self.assertEqual(words, [2, 0x80, 0xD2 | nrzi.LAST_BYTE])       # command: 3 idle bits - 1; SYNC 80; PID 2 and its complement

    def testATokenHasItsTwoPayloadBytesAndOneLastFlag(self):
        words = nrzi.packetWords(tokenPacket(PID_IN, 1, 0))
        self.assertEqual(words[0], 0)
        self.assertEqual([w & 0xFF for w in words[1:]], [0x80, 0x69, 0x01, 0xE8])
        self.assertEqual([bool(w & nrzi.LAST_BYTE) for w in words[1:]], [False, False, False, True])

    def testAtLeastOneIdleBit(self):
        with self.assertRaises(ValueError):
            nrzi.packetWords(handshake(PID_ACK), gapBits=0)

    def testTheWordsAreTheBytesOfTheBitsTheProgramShifts(self):
        packet = dataPacket(PID_DATA0, bytes(range(8)))
        data = [w & 0xFF for w in nrzi.packetWords(packet)[1:]]
        self.assertEqual([b for byte in data for b in bitsOf(bytes([byte]))], SYNC_BITS + bitsOf(bytes([pidByte(packet.pid)]) + packet.payload))

    def testTheExpectedWaveformIsTheCodecs(self):
        packet = tokenPacket(PID_IN, 0, 0)
        self.assertEqual(nrzi.expectedSymbols(packet), encode(packet))


class ScriptTest(unittest.TestCase):
    def testTheScriptCoversStuffingInTheMiddleAndAtTheEnd(self):
        packets = [p for p, _ in nrzi.packetsForScript()]
        stuffed = sum(len(stuff(SYNC_BITS + bitsOf(bytes([pidByte(p.pid)]) + p.payload))) - len(SYNC_BITS + bitsOf(bytes([pidByte(p.pid)]) + p.payload)) for p in packets)
        self.assertGreaterEqual(stuffed, 20)
        self.assertGreaterEqual(sum(nrzi.trailingStuff(p) for p in packets), 3)

    def testNoFrameIsTooBigAndNoPacketIsSplit(self):
        packets = nrzi.packetsForScript()
        frames = nrzi.framesForScript(packets)
        self.assertTrue(all(1 <= len(f) <= MAX_DATA_WORDS for f in frames))
        self.assertEqual(sum(len(f) for f in frames), sum(len(nrzi.packetWords(p, g)) for p, g in packets))
        for frame in frames:
            i, count = 0, 0
            while i < len(frame):                       # command word, then bytes up to the one with the last flag
                i += 1
                while not frame[i] & nrzi.LAST_BYTE:
                    i += 1
                i += 1
                count += 1
            self.assertEqual(i, len(frame))


if __name__ == "__main__":
    unittest.main()
