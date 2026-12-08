#!/usr/bin/env python3
"""Unit tests for PioSwd.py with a fake target that speaks the shifter primitives (run: python3 Tools/PioSwdTest.py)."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrame import DEFAULT_DATA_WORDS
from PioLink import LinkError
from PioSwd import (
    ACK_FAULT,
    ACK_OK,
    ACK_WAIT,
    JTAG_TO_SWD,
    SwdError,
    ackFromWord,
    connect,
    dormantToSwd,
    groups,
    jtagToSwd,
    packet,
    parity,
    primWords,
    readBits,
    readRegister,
    rxCount,
    targetSel,
    writeBits,
    writeRegister,
    writeScript,
)

TARGET_ID = 0x01002927
DPIDR = 0x0BC12477


class FakeTarget:
    """A multidrop SWD target at the level of the primitives: it decodes the request packets
    the host writes and answers the reads. It ignores everything until TARGETSEL names it."""

    def __init__(self, waits=0, ack=ACK_OK, badParity=False):
        self.selected, self.waits, self.forcedAck, self.badParity = False, waits, ack, badParity
        self.registers = {(False, 0x4): 0x00000000, (False, 0x8): 0}
        self.request, self.phase, self.onesRun, self.writes = None, "idle", 0, []

    def write(self, bits, value):
        if bits == 32 and value == 0xFFFFFFFF:
            self.onesRun += 32
            if self.onesRun >= 64:
                self.selected, self.request, self.phase = False, None, "idle"
            return
        self.onesRun = 0
        if self.phase == "idle" and bits == 8 and value & 1:
            ap, rnw, a2, a3 = (value >> 1) & 1, (value >> 2) & 1, (value >> 3) & 1, (value >> 4) & 1
            assert (value >> 5) & 1 == parity(ap << 0 | rnw << 1 | a2 << 2 | a3 << 3), "bad request parity"
            self.request = (bool(ap), bool(rnw), (a3 << 3) | (a2 << 2))
            self.phase = "ack"
        elif self.phase in ("wdata", "wparity"):
            if bits == 32:
                self.data, self.phase = value, "wparity"
            else:
                assert value == parity(self.data), "bad write parity"
                key = (self.request[0], self.request[2])
                self.registers[key] = self.data
                self.writes.append((key, self.data))
                self.phase = "idle"
        elif self.phase == "tsel":
            if bits == 32:
                self.tselValue = value
            else:
                self.selected = self.tselValue == TARGET_ID
                self.phase = "idle"

    def read(self, bits):
        ap, rnw, address = self.request or (False, True, 0)
        if self.phase == "ack" and bits == 4:
            if not rnw and address == 0xC and not ap:                  # TARGETSEL: nobody answers
                self.phase = "tsel1"
                return 0xF0000000
            if not self.selected:
                self.phase = "idle"
                return 0xF0000000                                       # floating high: ack 7
            ack = self.forcedAck
            if self.waits:
                self.waits, ack = self.waits - 1, ACK_WAIT
            self.phase = ("rdata" if rnw else "wtrn") if ack == ACK_OK else "abort"
            return (ack << 1) << 28
        if self.phase == "tsel1" and bits == 1:
            self.phase = "tsel"
            return 0x80000000
        if self.phase == "rdata" and bits == 32:
            value = DPIDR if address == 0 else self.registers.get((ap, address), 0)
            self.value = value
            return value
        if self.phase == "rdata" and bits == 2:
            self.phase = "idle"
            return (parity(self.value) ^ int(self.badParity)) << 30
        if self.phase == "wtrn" and bits == 1:
            self.phase = "wdata"
            return 0
        if self.phase == "abort" and bits == 1:
            self.phase = "idle"
            return 0
        return 0xFFFFFFFF


class FakeLink:
    """Stands in for Link: decodes the data frames into primitives and runs them on the target.

    `statuses` lists the acknowledge statuses to answer the frames with before the usual 0; a frame
    answered with a non-zero status has no effect, as on the FPGA."""

    def __init__(self, target, statuses=()):
        self.target, self.out, self.frames, self.statuses, self.lastStatus = target, [], 0, list(statuses), 0

    def send(self, frame):
        self.frames += 1
        self.lastStatus = self.statuses.pop(0) if self.statuses else 0
        if self.lastStatus:
            return
        words = [int.from_bytes(frame[4 + 4 * i:8 + 4 * i], "little") for i in range(frame[3])]
        i = 0
        while i < len(words):
            command = words[i]
            bits, isWrite = (command & 31) + 1, bool(command & 32)
            if isWrite:
                self.target.write(bits, words[i + 1])
                i += 2
            else:
                self.out.append(self.target.read(bits))
                i += 1

    def expectAck(self, timeout=1.0, engine=0):
        return self.lastStatus

    def expectOk(self, what, timeout=1.0):
        pass

    def readWords(self, count, timeout=1.0):
        words, self.out = self.out[:count], self.out[count:]
        assert len(words) == count, "the fake target produced too few words"
        return words


class PioSwdTest(unittest.TestCase):
    def testRequestPacketsAreTheKnownBytes(self):
        self.assertEqual(packet(False, True, 0x0), 0xA5)     # read DPIDR
        self.assertEqual(packet(False, False, 0x0), 0x81)    # write ABORT
        self.assertEqual(packet(False, True, 0x4), 0x8D)     # read CTRL/STAT
        self.assertEqual(packet(False, False, 0x4), 0xA9)    # write CTRL/STAT
        self.assertEqual(packet(False, False, 0x8), 0xB1)    # write SELECT
        self.assertEqual(packet(False, True, 0xC), 0xBD)     # read RDBUFF
        self.assertEqual(packet(False, False, 0xC), 0x99)    # write TARGETSEL

    def testPrimitiveWords(self):
        self.assertEqual(primWords(writeBits(8, 0xA5)), [0x27, 0xA5])
        self.assertEqual(primWords(readBits(4)), [0x03])
        self.assertEqual(primWords(readBits(32)), [0x1F])
        self.assertEqual(primWords(writeBits(1, 0xFF)), [0x20, 1])        # the value is masked to the bit count
        with self.assertRaises(ValueError):
            readBits(33)

    def testJtagToSwdHasTheOnesAndThePatternBackToBack(self):
        bits = []
        for prim in jtagToSwd():
            assert prim.write
            bits += [(prim.value >> i) & 1 for i in range(prim.bits)]
        self.assertEqual(bits[:64], [1] * 64)                                   # at least 50 clocks high
        self.assertEqual(sum(b << i for i, b in enumerate(bits[64:80])), JTAG_TO_SWD)   # 0xE79E directly after
        self.assertEqual(bits[80:144], [1] * 64)                                # at least 50 clocks high again
        self.assertEqual(bits[144:], [0] * 8)                                   # then idle clocks, and nothing else

    def testDormantWakeUpSequence(self):
        prims = dormantToSwd()
        bits = []
        for prim in prims:
            assert prim.write
            bits += [(prim.value >> i) & 1 for i in range(prim.bits)]
        alert = int.from_bytes(bytes([0x92, 0xF3, 0x09, 0x62, 0x95, 0x2D, 0x85, 0x86,
                                      0xE9, 0xAF, 0xDD, 0xE3, 0xA2, 0x0E, 0xBC, 0x19]), "little")
        self.assertEqual(bits[:8], [1] * 8)                                    # at least 8 clocks high
        self.assertEqual(sum(b << i for i, b in enumerate(bits[8:136])), alert)        # the selection alert, LSB first
        self.assertEqual(bits[136:140], [0, 0, 0, 0])                          # 4 idle clocks
        self.assertEqual(bits[140:148], [0, 1, 0, 1, 1, 0, 0, 0])              # the activation code 0x1A, LSB first
        self.assertEqual(bits[148:148 + 64], [1] * 64)                         # then a line reset

    def testParityIsEven(self):
        self.assertEqual(parity(0), 0)
        self.assertEqual(parity(0b111), 1)
        self.assertEqual(parity(0xFFFFFFFF), 0)

    def testAckFromWord(self):
        self.assertEqual(ackFromWord((ACK_OK << 1) << 28), ACK_OK)
        self.assertEqual(ackFromWord((ACK_WAIT << 1) << 28), ACK_WAIT)
        self.assertEqual(ackFromWord((ACK_FAULT << 1 | 1) << 28), ACK_FAULT)      # the turnaround bit is ignored

    def testGroupsNeverSplitAPrimitiveAndFitAFrame(self):
        prims = [writeBits(32, 1)] * 5 + [readBits(4)] * 3
        for group in groups(prims):
            self.assertLessEqual(sum(len(primWords(p)) for p in group), DEFAULT_DATA_WORDS)
        self.assertEqual([p for g in groups(prims) for p in g], prims)
        self.assertEqual(sum(rxCount(g) for g in groups(prims)), 3)

    def testConnectAndReadDpidr(self):
        target = FakeTarget()
        link = FakeLink(target)
        connect(link, TARGET_ID)
        self.assertTrue(target.selected)
        self.assertEqual(readRegister(link, False, 0), DPIDR)

    def testWrongTargetIdLeavesTheTargetDeaf(self):
        target = FakeTarget()
        link = FakeLink(target)
        connect(link, 0x11002927)
        self.assertFalse(target.selected)
        with self.assertRaisesRegex(SwdError, "no acknowledge"):
            readRegister(link, False, 0)

    def testWriteThenReadBack(self):
        target = FakeTarget()
        link = FakeLink(target)
        connect(link, TARGET_ID)
        writeRegister(link, False, 0x8, 0x00000010)
        self.assertEqual(target.writes[-1], ((False, 0x8), 0x10))
        writeRegister(link, False, 0x4, 0x50000000)
        self.assertEqual(readRegister(link, False, 0x4), 0x50000000)

    def testWaitIsRetried(self):
        target = FakeTarget(waits=3)
        link = FakeLink(target)
        connect(link, TARGET_ID)
        self.assertEqual(readRegister(link, False, 0), DPIDR)
        self.assertEqual(target.waits, 0)

    def testWaitForeverGivesUp(self):
        target = FakeTarget(waits=100)
        link = FakeLink(target)
        connect(link, TARGET_ID)
        with self.assertRaisesRegex(SwdError, "WAIT"):
            readRegister(link, False, 0, retries=4)

    def testDamagedFramesAreResentAndHaveNoEffect(self):
        target = FakeTarget()
        link = FakeLink(target, statuses=[1, 4, 6])            # bad checksum, timeout, FIFO full, then good
        connect(link, TARGET_ID)
        self.assertTrue(target.selected)
        self.assertEqual(readRegister(link, False, 0), DPIDR)

    def testAFrameThatKeepsFailingGivesUp(self):
        link = FakeLink(FakeTarget(), statuses=[1] * 20)
        with self.assertRaisesRegex(LinkError, "bad checksum"):
            connect(link, TARGET_ID)

    def testARefusedFrameThatIsNotDamageIsNotResent(self):
        link = FakeLink(FakeTarget(), statuses=[5])             # engine not running: resending cannot help
        with self.assertRaisesRegex(LinkError, "not running"):
            connect(link, TARGET_ID)
        self.assertEqual(link.frames, 1)

    def testFaultIsReported(self):
        target = FakeTarget(ack=ACK_FAULT)
        link = FakeLink(target)
        connect(link, TARGET_ID)
        with self.assertRaisesRegex(SwdError, "FAULT"):
            readRegister(link, False, 0)

    def testParityErrorIsReported(self):
        target = FakeTarget(badParity=True)
        link = FakeLink(target)
        connect(link, TARGET_ID)
        with self.assertRaisesRegex(SwdError, "parity"):
            readRegister(link, False, 0)

    def testTargetSelHasNoAckPhaseData(self):
        words = [w for p in targetSel(TARGET_ID) for w in primWords(p)]
        self.assertEqual(words[:2], [0x27, 0x99])           # the TARGETSEL request packet
        self.assertEqual(words[2], 0x03)                    # turnaround and the 3 ack bits, ignored
        self.assertEqual(words[3], 0x00)                    # one more turnaround clock

    def testScriptFilesMatchTheirReceiveCounts(self):
        with tempfile.TemporaryDirectory() as tmp:
            count = writeScript(f"{tmp}/Swd_", TARGET_ID)
            counts = [int(x) for x in Path(f"{tmp}/Swd_rx.txt").read_text().split()]
            self.assertEqual(len(counts), count)
            self.assertEqual(sum(counts), 14)               # the words the testbench expects back
            self.assertTrue(all(Path(f"{tmp}/Swd_{i}.hex").exists() for i in range(count)))
            self.assertTrue(all(len(Path(f"{tmp}/Swd_{i}.hex").read_text().split()) <= 4 + 4 * DEFAULT_DATA_WORDS + 1
                                for i in range(count)))

if __name__ == "__main__":
    unittest.main()
