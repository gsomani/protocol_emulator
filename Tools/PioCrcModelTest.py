#!/usr/bin/env python3
"""Tests of PioCrcModel.py against independent references (run: python3 Tools/PioCrcModelTest.py)."""

import binascii
import random
import sys
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import PioCrcModel as m
from PioUsb import crc16, crc5


class KnownValuesTest(unittest.TestCase):
    CHECK = b"123456789"

    def testTheCataloguesCheckValues(self):
        self.assertEqual(m.checksum(m.CRC16_USB, self.CHECK), 0xB4C8)
        self.assertEqual(m.checksum(m.CRC5_USB, self.CHECK), 0x19)
        self.assertEqual(m.checksum(m.CRC32, self.CHECK), 0xCBF43926)
        self.assertEqual(m.checksum(m.CRC16_XMODEM, self.CHECK, shiftRight=False), 0x31C3)       # MSB first on the wire: a left-shifting out

    def testAgainstZlibAndBinascii(self):
        rnd = random.Random(1)
        for _ in range(50):
            data = bytes(rnd.randrange(256) for _ in range(rnd.randrange(0, 40)))
            self.assertEqual(m.checksum(m.CRC32, data), zlib.crc32(data))
            self.assertEqual(m.checksum(m.CRC16_XMODEM, data, shiftRight=False), binascii.crc_hqx(data, 0))

    def testAgainstPioUsb(self):
        rnd = random.Random(2)
        for _ in range(50):
            data = bytes(rnd.randrange(256) for _ in range(rnd.randrange(0, 12)))
            self.assertEqual(m.checksum(m.CRC16_USB, data), crc16(data))
            field = rnd.randrange(1 << 11)                     # an address and an endpoint: 11 bits, LSB first
            self.assertEqual(m.value(m.CRC5_USB, m.feed(m.CRC5_USB, m.CRC5_USB.init, field, 11)), crc5(field))

    def testResiduesOfGoodPackets(self):
        rnd = random.Random(3)
        for config, crcOf in ((m.CRC16_USB, lambda d: crc16(d).to_bytes(2, "little")), (m.CRC32, lambda d: zlib.crc32(d).to_bytes(4, "little"))):
            for _ in range(20):
                data = bytes(rnd.randrange(256) for _ in range(rnd.randrange(0, 12)))
                register = m.feedBytes(config, config.init, data + crcOf(data))
                self.assertTrue(m.good(config, register) == 0xFFFFFFFF, f"{config}: {register:#x}")
        field = 0x1A5
        register = m.feed(m.CRC5_USB, m.CRC5_USB.init, field, 11)
        register = m.feed(m.CRC5_USB, register, crc5(field), 5)
        self.assertEqual(m.good(m.CRC5_USB, register), 0xFFFFFFFF)

    def testABadPacketIsNotGood(self):
        data = b"abc"
        register = m.feedBytes(m.CRC16_USB, m.CRC16_USB.init, data + (crc16(data) ^ 1).to_bytes(2, "little"))
        self.assertEqual(m.good(m.CRC16_USB, register), 0)


def engineChain(config, register, bits):
    """PioCrc.sv on a register in the engine's domain: the feedback is always bit 31 and the polynomial is the engine's (left-aligned) one."""
    poly = m.engineWords(config)[0]
    for bit in bits:
        register = ((register << 1) & 0xFFFFFFFF) ^ (poly if ((register >> 31) ^ bit) & 1 else 0)
    return register


class EngineDomainTest(unittest.TestCase):
    def testTheEngineChainIsTheBitByBitDefinition(self):
        rnd = random.Random(4)
        for _ in range(500):
            width = rnd.randrange(1, 33)
            config = m.CrcConfig(width, rnd.getrandbits(width), 0, 0, 0, bool(rnd.getrandbits(1)))
            crc = rnd.getrandbits(width)
            bits = [rnd.getrandbits(1) for _ in range(rnd.randrange(1, 17))]
            expected = crc
            for bit in bits:
                expected = m.step(config, expected, bit)
            got = m.fromEngine(config, engineChain(config, m.toEngine(config, crc), bits))
            self.assertEqual(got, expected, f"{config} {bits}")

    def testTheConversionsRoundTrip(self):
        rnd = random.Random(5)
        for width in range(1, 33):
            for reflected in (False, True):
                config = m.CrcConfig(width, 0, 0, 0, 0, reflected)
                value = rnd.getrandbits(width)
                self.assertEqual(m.fromEngine(config, m.toEngine(config, value)), value)
                self.assertEqual(m.toEngine(config, value) & ((1 << (32 - width)) - 1) if not reflected else m.toEngine(config, value) & ((1 << (32 - width)) - 1), 0,
                                 "the low bits of a left-aligned number are zero")

    def testTheWordsOfTheStandardCrcs(self):
        self.assertEqual(m.engineWords(m.CRC16_USB), (0x80050000, 0xFFFF0000, 0xFFFF0000, 0x800D0000))
        self.assertEqual(m.engineWords(m.CRC5_USB), (0x28000000, 0xF8000000, 0xF8000000, 0x60000000))
        self.assertEqual(m.engineWords(m.CRC16_XMODEM), (0x10210000, 0, 0, 0))
        self.assertEqual(m.engineWords(m.CrcConfig(1, 1, 0, 1, 0, True)), (0x80000000, 0, 0x80000000, 0))

    def testWhatMovReads(self):
        register = m.feedBytes(m.CRC16_USB, m.CRC16_USB.init, b"123456789")
        self.assertEqual(m.readValue(m.CRC16_USB, register), 0xB4C8)                  # reflected: the natural value, right-aligned
        register = m.feedBytes(m.CRC16_XMODEM, 0, b"123456789", shiftRight=False)
        self.assertEqual(m.readValue(m.CRC16_XMODEM, register), 0x31C30000)           # MSB-first: left-aligned


class HardwareCountsTest(unittest.TestCase):
    def testOnlyTheTapsFeed(self):
        c = m.PARITY
        for count in (1, 2, 4, 8):
            self.assertEqual(m.hardwareFeed(c, 0, 1, count, True), 1)
        for count in (3, 5, 6, 7, 9, 11, 16, 32):
            self.assertEqual(m.hardwareFeed(c, 0, 1, count, True), 0, f"a shift of {count} bits does not feed")

    def testAChunkIsItsBitsOneAtATime(self):
        c = m.CRC16_USB
        for shiftRight in (True, False):
            whole = m.hardwareFeed(c, c.init, 0xA5, 8, shiftRight)
            bits = c.init
            for bit in m.wireBits(0xA5, 8, shiftRight):
                bits = m.hardwareFeed(c, bits, bit, 1, True)
            self.assertEqual(whole, bits)


class FeedOrderTest(unittest.TestCase):
    def testRightShiftsGoLSBFirstAndLeftShiftsMSBFirst(self):
        self.assertEqual(m.wireBits(0b0001, 4, True), [1, 0, 0, 0])
        self.assertEqual(m.wireBits(0b0001, 4, False), [0, 0, 0, 1])

    def testAChunkIsTheSameAsItsBitsOneAtATime(self):
        c = m.CRC16_USB
        for shiftRight in (True, False):
            whole = m.feed(c, c.init, 0xBEEF, 16, shiftRight)
            parts = m.feed(c, m.feed(c, c.init, 0xBE, 8, shiftRight) if not shiftRight else m.feed(c, c.init, 0xEF, 8, shiftRight), 0xEF if not shiftRight else 0xBE, 8, shiftRight)
            self.assertEqual(whole, parts)

    def testParity(self):
        for data in (0, 1, 0x80, 0xFF, 0xA5, 0x7E):
            self.assertEqual(m.value(m.PARITY, m.feed(m.PARITY, 0, data, 8)), bin(data).count("1") & 1)
        odd = m.CrcConfig(1, 1, 1, 0, 0, False)             # init 1: odd parity (the PS/2 and SWD parity bit)
        for data in (0, 1, 0xFF, 0x3C):
            self.assertEqual(m.value(odd, m.feed(odd, odd.init, data, 8)), (bin(data).count("1") & 1) ^ 1)


if __name__ == "__main__":
    unittest.main()
