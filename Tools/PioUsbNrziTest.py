#!/usr/bin/env python3
"""Unit tests for PioUsbNrzi.py (run: python3 Tools/PioUsbNrziTest.py). The program itself is tested by PioUsbNrziTb in simulation."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import PioUsbNrzi as nrzi
from PioFrame import MAX_DATA_WORDS
from PioUsb import (PID_ACK, PID_DATA0, PID_DATA1, PID_IN, PID_SETUP, SYNC_BITS, bitsOf, dataPacket, decode, encode, handshake, pidByte, stuff, tokenPacket,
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
        cycles = round(12000e-6 * nrzi.PIO_HZ)                    # 324000 at 27 MHz; the engine's cycle rate is 27 MHz to the divider's 1/256
        self.assertEqual(nrzi.resetCycles(12000), cycles)
        self.assertEqual(nrzi.resetWord(12000), 1 | ((cycles - 1) << 1))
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
        self.assertEqual(nrzi.symbolText(packet), "".join(str(s) for s in encode(packet)))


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


class CrcTransmitterTest(unittest.TestCase):
    """UsbHostNrziCrc.pio: the words of a packet, and that the addresses the words carry are the blocks of the assembled program."""

    def goto(self, word):
        return (word >> nrzi.CRC_SHIFT) & 0x3F

    def testADataPacketGoesOutWithoutItsCrcAndWithTwoPlaceholders(self):
        packet = dataPacket(PID_DATA0, bytes([1, 2, 3]))
        words = nrzi.crcPacketWords(packet, answer=True)
        self.assertEqual(words[0], 2)
        self.assertEqual([w & 0xFF for w in words[1:6]], nrzi.packetBytes(dataPacket(PID_DATA0, bytes([1, 2, 3])))[:5])
        self.assertEqual([self.goto(w) for w in words[1:]],
                         [nrzi.CRC_CONT, nrzi.CRC_START, nrzi.CRC_CONT, nrzi.CRC_CONT, nrzi.CRC_APPEND, nrzi.CRC_HI, nrzi.CRC_LAST])
        self.assertEqual(words[-2] & 0xFF, 0)
        self.assertEqual(words[-1] & 0xFF, 0)

    def testOneDataByteStartsAndAppendsInTheSamePacket(self):
        words = nrzi.crcPacketWords(dataPacket(PID_DATA1, bytes([0x55])))
        self.assertEqual([self.goto(w) for w in words[1:]], [nrzi.CRC_CONT, nrzi.CRC_START, nrzi.CRC_APPEND, nrzi.CRC_HI, nrzi.CRC_LAST])

    def testAnEmptyDataPacketAndOtherPacketsGoOutAsTheyAre(self):
        for packet in (dataPacket(PID_DATA1, b""), handshake(PID_ACK), tokenPacket(PID_SETUP, 5, 1)):
            words = nrzi.crcPacketWords(packet)
            self.assertEqual([w & 0xFF for w in words[1:]], nrzi.packetBytes(packet))
            self.assertEqual([self.goto(w) for w in words[1:]], [nrzi.CRC_CONT] * (len(words) - 2) + [nrzi.CRC_LAST])

    def testAWrongCrcIsRefused(self):
        packet = dataPacket(PID_DATA0, bytes([1, 2, 3]))
        bad = type(packet)(packet.pid, packet.payload[:-1] + bytes([packet.payload[-1] ^ 1]))
        with self.assertRaises(ValueError):
            nrzi.crcPacketWords(bad)

    def testTheAddressesAreTheBlocksOfTheProgram(self):
        """The assembled words at those addresses: the CRC reset (`set crc, 3`: SET, destination 101, value 3), the stop (value 0), the placeholder pulls and the wrap word."""
        import subprocess
        tool = Path(__file__).resolve().parent / "PioToHex" / "target" / "release" / "PioToHex"
        if not tool.exists():
            self.skipTest("PioToHex is not built")
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run([str(tool), str(Path(__file__).resolve().parent.parent / "Pico/src/PioPrograms/UsbHostNrziCrc.pio"), f"{tmp}/P"], check=True)
            words = [int(line, 16) for line in Path(f"{tmp}/P.hex").read_text().split()]
        self.assertEqual(len(words), 43)
        self.assertEqual(words[nrzi.CRC_START], 0xE0A3)                 # set crc, 3
        self.assertEqual(words[nrzi.CRC_APPEND], 0xE0A0)                # set crc, 0
        self.assertEqual(words[nrzi.CRC_HI] & 0xFFF8, 0xA0E0 & 0xFFF8)  # mov osr, crc: the first word of hiPrep
        self.assertEqual(words[nrzi.CRC_LAST], 0xAE42)                  # nop [14]
        self.assertEqual(words[nrzi.CRC_CONT] >> 13, 0)                 # jmp bit [12]
        self.assertEqual(words[nrzi.CRC_CONT] & 0x1F00, 12 << 8)


if __name__ == "__main__":
    unittest.main()
