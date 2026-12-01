#!/usr/bin/env python3
"""Unit tests for PioUsbNrzi.py (run: python3 Tools/PioUsbNrziTest.py). The program itself is tested by PioUsbNrziTb in simulation."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import PioUsbNrzi as nrzi
from PioFrame import MAX_DATA_WORDS
from PioUsb import (PID_ACK, PID_DATA0, PID_IN, PID_SETUP, SYNC_BITS, bitsOf, dataPacket, decode, encode, handshake, pidByte, stuff, tokenPacket,
                    wordsToSymbols)
from UsbDeviceModel import UsbDevice


class WordsTest(unittest.TestCase):
    def testAnAckIsSyncAndPid(self):
        words = nrzi.packetWords(handshake(PID_ACK))
        self.assertEqual(words, [0, 0x80, 0xD2 | nrzi.LAST_BYTE])        # command 0: a packet, no answer; SYNC 80; PID 2 and its complement

    def testTheAnswerBitIsBit1OfTheCommand(self):
        self.assertEqual(nrzi.packetWords(handshake(PID_ACK), answer=True)[0], 2)
        self.assertEqual(nrzi.packetWords(handshake(PID_ACK), answer=False)[0], 0)

    def testAResetIsBit0AndTheCyclesLessOne(self):
        self.assertEqual(nrzi.resetCycles(12000), 324000)
        self.assertEqual(nrzi.resetWord(12000), 1 | (323999 << 1))
        self.assertEqual(nrzi.resetWord(12000) & 1, 1)
        self.assertEqual(nrzi.commandWord(True) & 1, 0, "a packet's command word has bit 0 clear")
        with self.assertRaises(ValueError):
            nrzi.resetWord(0)

    def testATokenHasItsTwoPayloadBytesAndOneLastFlag(self):
        words = nrzi.packetWords(tokenPacket(PID_IN, 1, 0))
        self.assertEqual(words[0], 0)
        self.assertEqual([w & 0xFF for w in words[1:]], [0x80, 0x69, 0x01, 0xE8])
        self.assertEqual([bool(w & nrzi.LAST_BYTE) for w in words[1:]], [False, False, False, True])

    def testTheWordsAreTheBytesOfTheBitsTheProgramShifts(self):
        packet = dataPacket(PID_DATA0, bytes(range(8)))
        data = [w & 0xFF for w in nrzi.packetWords(packet)[1:]]
        self.assertEqual([b for byte in data for b in bitsOf(bytes([byte]))], SYNC_BITS + bitsOf(bytes([pidByte(packet.pid)]) + packet.payload))

    def testTheExpectedWaveformIsTheCodecs(self):
        packet = tokenPacket(PID_IN, 0, 0)
        self.assertEqual(nrzi.expectedSymbols(packet), encode(packet))


class TwoEngineTest(unittest.TestCase):
    def testAResetResetsTheDeviceAndProducesNoWords(self):
        device = UsbDevice()
        device.address = 5
        model = nrzi.TwoEngineBusModel(device)
        self.assertEqual(model.feed([nrzi.resetWord(12000)]), [])
        self.assertEqual(device.address, 0)


    def testAPacketThatExpectsNoAnswerProducesNoWords(self):
        model = nrzi.TwoEngineBusModel(UsbDevice())
        self.assertEqual(model.feed(nrzi.packetWords(tokenPacket(PID_SETUP, 0, 0), answer=False)), [])

    def testAnAnswerIsEightWordsOfRawSymbolsThatDecode(self):
        model = nrzi.TwoEngineBusModel(UsbDevice())
        setup = bytes([0x80, 6, 0, 1, 0, 0, 8, 0])
        model.feed(nrzi.packetWords(tokenPacket(PID_SETUP, 0, 0)))
        words = model.feed(nrzi.packetWords(dataPacket(PID_DATA0, setup), answer=True))
        self.assertEqual(len(words), nrzi.RX_WORDS)
        self.assertEqual(decode(wordsToSymbols(words)).pid, PID_ACK)

    def testASilentDeviceGivesTheTimeOutWord(self):
        model = nrzi.TwoEngineBusModel(UsbDevice())
        self.assertEqual(model.feed(nrzi.packetWords(tokenPacket(PID_IN, 9, 0), answer=True)), [0xFFFFFFFF])     # not its address

    def testAWholeEnumerationRunsOnThePair(self):
        device = UsbDevice()
        link = nrzi.TwoEngineRecordingLink(device)
        nrzi.TwoEngineUsbHost(link).enumerate(polls=3)
        self.assertEqual((device.address, device.config, device.counter), (5, 1, 3))
        self.assertGreater(len(link.frames), 30)


class ScriptTest(unittest.TestCase):
    def testTheScriptCoversStuffingInTheMiddleAndAtTheEnd(self):
        packets = nrzi.packetsForScript()
        stuffed = sum(len(stuff(SYNC_BITS + bitsOf(bytes([pidByte(p.pid)]) + p.payload))) - len(SYNC_BITS + bitsOf(bytes([pidByte(p.pid)]) + p.payload)) for p in packets)
        self.assertGreaterEqual(stuffed, 20)
        self.assertGreaterEqual(sum(nrzi.trailingStuff(p) for p in packets), 3)

    def testTheScriptHasResetsAtBothEnds(self):
        items = nrzi.scriptItems()
        self.assertEqual((items[0][0], items[-1][0]), ("reset", "reset"))
        self.assertEqual([kind for kind, _ in items[1:-1]], ["packet"] * (len(items) - 2))

    def testNoFrameIsTooBigAndNoCommandIsSplit(self):
        items = nrzi.scriptItems()
        frames = nrzi.framesForScript(items)
        self.assertTrue(all(1 <= len(f) <= MAX_DATA_WORDS for f in frames))
        self.assertEqual(sum(len(f) for f in frames), sum(1 if kind == "reset" else len(nrzi.packetWords(value)) for kind, value in items))
        commands = 0
        for frame in frames:
            i = 0
            while i < len(frame):
                if frame[i] & nrzi.RESET_COMMAND:         # a reset is a command word alone
                    i += 1
                else:                                     # a packet: the command word, then bytes up to the one with the last flag
                    i += 1
                    while not frame[i] & nrzi.LAST_BYTE:
                        i += 1
                    i += 1
                commands += 1
            self.assertEqual(i, len(frame))
        self.assertEqual(commands, len(items))


if __name__ == "__main__":
    unittest.main()
