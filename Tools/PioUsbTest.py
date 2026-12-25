#!/usr/bin/env python3
"""Unit tests for PioUsb.py and UsbDeviceModel.py (run: python3 Tools/PioUsbTest.py)."""

import random
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import PioUsb as usb
from PioFrame import parseDataFrame
from PioUsb import (
    J, K, SE0, PID_ACK, PID_DATA0, PID_DATA1, PID_IN, PID_NAK, PID_OUT, PID_SETUP, PID_STALL, TIMEOUT_WORD, Packet, RecordingLink,
    UsbError, UsbHost, commandWord, crc16, dataBytes, dataPacket, decode, encode, handshake, nrzi, stuff, symbolsToWords,
    tokenFields, tokenPacket, unstuff, wordsToSymbols,
)
from UsbDeviceModel import CONFIG_DESCRIPTOR, DEVICE_DESCRIPTOR, UsbDevice, report


def host(device=None):
    link = RecordingLink(device or UsbDevice())
    h = UsbHost(link)
    h.RESET_US = 0
    return h, link


class CodecTest(unittest.TestCase):
    def testTokensAreTheKnownBytes(self):
        self.assertEqual(tokenPacket(PID_SETUP, 0, 0).payload.hex(), "0010")       # 2D 00 10
        self.assertEqual(tokenPacket(PID_IN, 1, 0).payload.hex(), "01e8")          # 69 01 E8
        self.assertEqual(tokenPacket(PID_OUT, 1, 0).payload.hex(), "01e8")         # E1 01 E8
        self.assertEqual(usb.pidByte(PID_SETUP), 0x2D)
        self.assertEqual(usb.pidByte(PID_IN), 0x69)
        self.assertEqual(usb.pidByte(PID_DATA0), 0xC3)
        self.assertEqual(usb.pidByte(PID_DATA1), 0x4B)

    def testCrc16OfTheClassicGetDescriptorRequest(self):
        self.assertEqual(crc16(bytes.fromhex("8006000100001200")).to_bytes(2, "little").hex(), "e0f4")   # C3 80 06 ... E0 F4
        self.assertEqual(crc16(b""), 0)                                            # 4B 00 00, the zero-length DATA1

    def testCrc16ResidueIsTheConstant(self):
        data = bytes(random.Random(1).randrange(256) for _ in range(8))
        register = 0xFFFF
        for byte in data + crc16(data).to_bytes(2, "little"):
            register ^= byte
            for _ in range(8):
                register = (register >> 1) ^ 0xA001 if register & 1 else register >> 1
        self.assertEqual(register, 0xB001)

    def testEveryAddressAndEndpointTokenChecksOut(self):
        for address in range(0, 128, 7):
            for endpoint in range(16):
                self.assertEqual(tokenFields(tokenPacket(PID_IN, address, endpoint)), (address, endpoint))

    def testADamagedTokenFailsItsCrc(self):
        packet = tokenPacket(PID_IN, 5, 1)
        broken = Packet(packet.pid, bytes([packet.payload[0] ^ 1, packet.payload[1]]))
        with self.assertRaisesRegex(UsbError, "CRC5"):
            tokenFields(broken)

    def testSyncIsKJKJKJKK(self):
        self.assertEqual(nrzi(usb.SYNC_BITS), [K, J, K, J, K, J, K, K])

    def testStuffingInsertsAZeroAfterSixOnes(self):
        self.assertEqual(stuff([1] * 6), [1] * 6 + [0])
        self.assertEqual(stuff([1] * 12), [1] * 6 + [0] + [1] * 6 + [0])
        self.assertEqual(stuff([1, 1, 1, 0, 1, 1, 1]), [1, 1, 1, 0, 1, 1, 1])
        self.assertEqual(unstuff(stuff([1] * 20 + [0, 1] * 3)), [1] * 20 + [0, 1] * 3)

    def testAMissingStuffedZeroIsAnError(self):
        with self.assertRaisesRegex(UsbError, "stuffing"):
            unstuff([1] * 7)

    def testPacketsEndWithEopAndRoundTrip(self):
        rng = random.Random(7)
        for _ in range(200):
            data = bytes(rng.randrange(256) for _ in range(rng.randrange(0, 9)))
            for packet in (dataPacket(rng.choice([PID_DATA0, PID_DATA1]), data), tokenPacket(PID_OUT, rng.randrange(128), rng.randrange(16)),
                           handshake(rng.choice([PID_ACK, PID_NAK, PID_STALL]))):
                symbols = encode(packet)
                self.assertEqual(symbols[-3:], [SE0, SE0, J])
                self.assertEqual(decode(symbols + [J] * 20), packet)

    def testAllOnesDataIsStuffedAndSurvives(self):
        packet = dataPacket(PID_DATA1, b"\xff" * 8)
        self.assertEqual(decode(encode(packet)), packet)
        self.assertGreater(len(encode(packet)), 8 + 8 + 64 + 16 + 3)               # the stuffed zeros

    def testDecodeRejectsBadInput(self):
        good = encode(handshake(PID_ACK))
        with self.assertRaisesRegex(UsbError, "EOP"):
            decode(good[:-3])
        with self.assertRaisesRegex(UsbError, "SYNC"):
            decode([J] * 8 + good[8:])
        broken = list(good)
        broken[10] = K if broken[10] == J else J                                   # flips a PID bit (and the bits after it)
        with self.assertRaises(UsbError):
            decode(broken)
        with self.assertRaisesRegex(UsbError, "invalid line state"):
            decode(good[:9] + [3] + good[10:])

    def testWordsPackSixteenSymbolsAndPadWithIdle(self):
        words = symbolsToWords([K, J, SE0] + [K] * 14)
        self.assertEqual(len(words), 2)
        self.assertEqual(words[0] & 0b111111, K | J << 2 | SE0 << 4)
        self.assertEqual(wordsToSymbols(words)[:17], [K, J, SE0] + [K] * 14)
        self.assertEqual(wordsToSymbols(words)[17:], [J] * 15)
        self.assertEqual(symbolsToWords([]), [])

    def testPaddingGoesInFrontForWhatTheHostSendsSoTheEopEndsTheWord(self):
        symbols = encode(tokenPacket(PID_IN, 3, 0))
        front = wordsToSymbols(symbolsToWords(symbols, front=True))
        self.assertEqual(front[-3:], [SE0, SE0, J])                                 # the word ends on the EOP
        self.assertEqual(front[-len(symbols):], symbols)
        self.assertTrue(all(s == J for s in front[:-len(symbols)]))                 # only idle in front
        back = wordsToSymbols(symbolsToWords(symbols))
        self.assertEqual(back[:len(symbols)], symbols)                              # the receiver's words pad behind

    def testTheHostNeverLeavesIdleJAfterAnEop(self):
        h, link = host()
        h.enumerate(polls=1)
        for frame in link.frames:
            words = parseDataFrame(frame)
            if words[0] & 15 in range(1, 16) and words[1] != 0 and words[-1] != 0xAAAAAAAA:    # a packet frame, not the reset
                self.assertEqual(wordsToSymbols(words[-1:])[-3:], [SE0, SE0, J])

    def testCommandWord(self):
        word = commandWord(3, 2, 100)
        self.assertEqual((word & 15, (word >> 4) & 15, word >> 8), (3, 2, round(100e-6 * usb.PIO_HZ / 2)))
        with self.assertRaisesRegex(UsbError, "at most 15"):
            commandWord(16, 0, 10)
        with self.assertRaises(UsbError):
            commandWord(1, 16, 10)

    def testTheEightByteSetupPacketsOfTheEnumerationFit(self):
        for request in (bytes([0x80, 6, 0, 1, 0, 0, 8, 0]), bytes([0, 5, 5, 0, 0, 0, 0, 0]), bytes([0x80, 6, 0, 2, 0, 0, 25, 0])):
            self.assertLessEqual(len(symbolsToWords(encode(dataPacket(PID_DATA0, request)))), usb.MAX_TX_WORDS)

    def testTheWorstCaseDataPacketIsAcceptedOrRejectedNotCorrupted(self):
        words = symbolsToWords(encode(dataPacket(PID_DATA0, b"\xff" * 8)))
        if len(words) <= usb.MAX_TX_WORDS:
            commandWord(len(words), 0, 10)
        else:
            with self.assertRaises(UsbError):
                commandWord(len(words), 0, 10)


class MakefileTest(unittest.TestCase):
    def testMakefileUsesTheSameLoadSettings(self):
        # the simulation's load frame is built from the Makefile's string: it must be what the board test loads
        makefile = (Path(__file__).resolve().parent.parent / "Makefile").read_text()
        line = next(l for l in makefile.splitlines() if l.startswith("usbLoadArgs :="))
        continued = makefile.splitlines()[makefile.splitlines().index(line) + 1]
        self.assertEqual((line.split(":=", 1)[1].rstrip("\\") + continued).replace("$(usbClkDiv)", usb.CLK_DIV_ARG).split(),
                         usb.LOAD_ARGS.split())
        # the Makefile's divider is the one PioUsb computes from the core clock
        divs = [l.split(":=", 1)[1].split("#")[0].strip() for l in makefile.splitlines() if l.startswith("usbClkDiv ")]
        self.assertEqual([float(d) for d in divs], [usb.CLK_DIV])


class DeviceTest(unittest.TestCase):
    def send(self, device, packet):
        return device.handle(packet)

    def setupRequest(self, device, request):
        self.send(device, tokenPacket(PID_SETUP, device.address, 0))
        return self.send(device, dataPacket(PID_DATA0, request))

    def testSetupIsAcknowledged(self):
        d = UsbDevice()
        self.assertEqual(self.setupRequest(d, bytes([0x80, 6, 0, 1, 0, 0, 18, 0])), handshake(PID_ACK))

    def testDeviceDescriptorInThreeChunks(self):
        d = UsbDevice()
        self.setupRequest(d, bytes([0x80, 6, 0, 1, 0, 0, 18, 0]))
        got, toggle = b"", PID_DATA1
        for size in (8, 8, 2):
            answer = d.handle(tokenPacket(PID_IN, 0, 0))
            self.assertEqual(answer.pid, toggle)
            data = dataBytes(answer)
            self.assertEqual(len(data), size)
            got += data
            d.handle(handshake(PID_ACK))
            toggle = PID_DATA0 if toggle == PID_DATA1 else PID_DATA1
        self.assertEqual(got, DEVICE_DESCRIPTOR)

    def testStatusOutEndsTheControlRead(self):
        d = UsbDevice()
        self.setupRequest(d, bytes([0x80, 6, 0, 1, 0, 0, 8, 0]))
        d.handle(tokenPacket(PID_IN, 0, 0))
        d.handle(handshake(PID_ACK))
        d.handle(tokenPacket(PID_OUT, 0, 0))
        self.assertEqual(d.handle(dataPacket(PID_DATA1, b"")), handshake(PID_ACK))
        self.assertEqual(d.handle(tokenPacket(PID_IN, 0, 0)), handshake(PID_NAK))   # nothing pending any more

    def testSetAddressTakesEffectAfterTheStatusStage(self):
        d = UsbDevice()
        self.setupRequest(d, bytes([0, 5, 9, 0, 0, 0, 0, 0]))
        self.assertEqual(d.address, 0)
        answer = d.handle(tokenPacket(PID_IN, 0, 0))
        self.assertEqual((answer.pid, dataBytes(answer)), (PID_DATA1, b""))
        self.assertEqual(d.address, 0)                                              # not until the ACK
        d.handle(handshake(PID_ACK))
        self.assertEqual(d.address, 9)
        self.assertIsNone(d.handle(tokenPacket(PID_IN, 0, 0)))                      # the old address is not answered

    def testTokensForAnotherAddressAreIgnored(self):
        d = UsbDevice()
        d.address = 5
        self.assertIsNone(d.handle(tokenPacket(PID_IN, 6, 0)))
        self.assertIsNone(d.handle(tokenPacket(PID_SETUP, 6, 0)))
        self.assertIsNone(d.handle(dataPacket(PID_DATA0, bytes(8))))                # no token pending for us

    def testAnUnknownRequestIsStalled(self):
        d = UsbDevice()
        self.assertEqual(self.setupRequest(d, bytes([0x40, 0x77, 0, 0, 0, 0, 0, 0])), handshake(PID_ACK))
        self.assertEqual(d.handle(tokenPacket(PID_IN, 0, 0)), handshake(PID_STALL))

    def testTheReportAdvancesOnlyWhenAcknowledged(self):
        d = UsbDevice()
        d.address, d.config = 5, 1
        first = d.handle(tokenPacket(PID_IN, 5, 1))
        again = d.handle(tokenPacket(PID_IN, 5, 1))                                 # no ACK in between: the same report
        self.assertEqual((first.pid, dataBytes(first)), (PID_DATA0, report(0)))
        self.assertEqual(again, first)
        d.handle(handshake(PID_ACK))
        after = d.handle(tokenPacket(PID_IN, 5, 1))
        self.assertEqual((after.pid, dataBytes(after)), (PID_DATA1, report(1)))

    def testEndpointOneNeedsAConfiguration(self):
        d = UsbDevice()
        self.assertEqual(d.handle(tokenPacket(PID_IN, 0, 1)), handshake(PID_STALL))

    def testResetClearsTheAddress(self):
        d = UsbDevice()
        d.address, d.config = 5, 1
        d.reset()
        self.assertEqual((d.address, d.config), (0, 0))

    def testAPacketWithABadCrcIsIgnored(self):
        d = UsbDevice()
        d.handle(tokenPacket(PID_SETUP, 0, 0))
        packet = dataPacket(PID_DATA0, bytes(8))
        broken = Packet(packet.pid, packet.payload[:-1] + bytes([packet.payload[-1] ^ 1]))
        self.assertIsNone(d.handle(broken))


class BusAndHostTest(unittest.TestCase):
    def testTheWholeEnumeration(self):
        h, link = host()
        found = h.enumerate(polls=3)
        self.assertEqual(found["deviceHead"], DEVICE_DESCRIPTOR[:8])
        self.assertEqual(found["device"], DEVICE_DESCRIPTOR)
        self.assertEqual(found["config"], CONFIG_DESCRIPTOR)
        self.assertEqual(found["address"], 5)
        self.assertEqual(found["reports"], [report(0), report(1), report(2)])

    def testEveryFrameIsOneCommandAndAtMost15Words(self):
        h, link = host()
        h.enumerate(polls=2)
        self.assertGreater(len(link.frames), 20)
        self.assertTrue(all(1 <= frame[3] <= 16 for frame in link.frames))

    def testResetIsOneLongSe0(self):
        h, link = host()
        h.reset()
        words = [int.from_bytes(f[4 + 4 * i:8 + 4 * i], "little") for f in link.frames for i in range(f[3])]
        self.assertEqual(words[0] & 15, 7)                                           # the command: 7 words to send
        self.assertEqual(words[1:-1], [0] * 6)                                      # SE0 words
        self.assertEqual(words[-1], 0xAAAAAAAA)                                      # the last is idle J
        self.assertEqual(len(link.frames), 2)                                       # the second frame is what ends the hold

    def testResetReturnsTheDeviceToAddressZero(self):
        device = UsbDevice()
        h, _ = host(device)
        h.enumerate(polls=1)
        self.assertEqual(device.address, 5)
        h.reset()
        self.assertEqual(device.address, 0)

    def testTheHostRetriesATransactionThatGetsNoAnswer(self):
        class Flaky(UsbDevice):
            drops = 2
            def handle(self, packet):
                answer = super().handle(packet)
                if answer is not None and Flaky.drops:
                    Flaky.drops -= 1
                    return None                                                      # the first two answers are lost
                return answer
        Flaky.drops = 2
        h, _ = host(Flaky())
        found = h.enumerate(polls=1)
        self.assertEqual(found["device"], DEVICE_DESCRIPTOR)
        self.assertEqual(h.retries, 2)
        self.assertGreater(h.retryPackets, 0)                                        # what the retries sent, for the device's counters

    def testTheHostGivesUpAfterThreeAttempts(self):
        class Mute(UsbDevice):
            def handle(self, packet):
                super().handle(packet)
                return None
        h, _ = host(Mute())
        with self.assertRaisesRegex(UsbError, "after 3 attempts"):
            h.getDescriptor(0, 1, 0, 8)
        self.assertEqual(h.retries, 3)

    def testASilentDeviceIsATimeoutWord(self):
        link = RecordingLink(UsbDevice())
        bus = link.bus
        words = [commandWord(3, 2, 100)] + symbolsToWords(encode(tokenPacket(PID_IN, 9, 0)))     # nobody at address 9
        self.assertEqual(bus.feed(words), [TIMEOUT_WORD])

    def testTheHostReportsNoAnswer(self):
        h, _ = host()
        with self.assertRaisesRegex(UsbError, "no answer"):
            h.getDescriptor(9, 1, 0, 8)                                              # a device at address 0 only
        self.assertEqual(h.retries, 3)

    def testAWrongPidIsReported(self):
        class Stubborn(UsbDevice):
            def onIn(self, endpoint):
                return handshake(PID_STALL)
        h, _ = host(Stubborn())
        with self.assertRaisesRegex(UsbError, "STALL"):
            h.getDescriptor(0, 1, 0, 8)

    def testANakIsReportedAsAnError(self):
        class Busy(UsbDevice):
            def onIn(self, endpoint):
                return handshake(PID_NAK)
        h, _ = host(Busy())
        with self.assertRaisesRegex(UsbError, "NAK"):
            h.getDescriptor(0, 1, 0, 8)

    def testANakOnTheInterruptEndpointKeepsTheDataToggle(self):
        class Idle(UsbDevice):
            naks = 1
            def onIn(self, endpoint):
                if endpoint == 1 and self.naks:
                    self.naks -= 1
                    return handshake(PID_NAK)                                        # nothing new to report yet
                return super().onIn(endpoint)
        h, _ = host(Idle())
        found = h.enumerate(polls=3)
        self.assertEqual(found["reports"], [None, report(0), report(1)])

    def testAnAnswerLongerThanTheReceiverIsCut(self):
        link = RecordingLink(UsbDevice())
        link.bus.device.address = 0
        link.bus.feed([commandWord(3, 0, 10)] + symbolsToWords(encode(tokenPacket(PID_SETUP, 0, 0))))
        link.bus.feed([commandWord(7, 0, 10)] + symbolsToWords(encode(dataPacket(PID_DATA0, bytes([0x80, 6, 0, 1, 0, 0, 18, 0])))))
        words = link.bus.feed([commandWord(3, 1, 10)] + symbolsToWords(encode(tokenPacket(PID_IN, 0, 0))))
        self.assertEqual(len(words), 1)                                              # one word: 16 symbols, SYNC and part of the PID


class ScriptTest(unittest.TestCase):
    def testScriptFiles(self):
        with tempfile.TemporaryDirectory() as tmp:
            count = usb.writeScript(f"{tmp}/Usb_")
            rx = [int(x) for x in Path(f"{tmp}/Usb_rx.txt").read_text().split()]
            expected = Path(f"{tmp}/Usb_exp.txt").read_text().split()
            self.assertEqual(len(rx), count)
            self.assertEqual(sum(rx), len(expected))
            self.assertTrue(all(Path(f"{tmp}/Usb_{i}.hex").exists() for i in range(count)))
            self.assertTrue(all(len(w) == 8 for w in expected))
            self.assertNotIn("ffffffff", expected)                                   # the script has no time-out in it


if __name__ == "__main__":
    unittest.main()
