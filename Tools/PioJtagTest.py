#!/usr/bin/env python3
"""Unit tests for PioJtag.py with a fake TAP that speaks the shifter primitives (run: python3 Tools/PioJtagTest.py)."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrame import DEFAULT_DATA_WORDS
from PioJtag import (
    JtagError,
    LinkError,
    Prim,
    bitsToInt,
    groups,
    idleClocks,
    primWords,
    readIdcode,
    reset,
    resetClocks,
    sampleBits,
    swdToJtagClocks,
    scan,
    scanClocks,
    scriptPhases,
    toPrims,
    writeScript,
)

IDCODE = 0x1BA00477

# the 16 TAP states and where TMS 0 and 1 lead from each
NEXT = {
    "reset": ("idle", "reset"), "idle": ("idle", "drSelect"),
    "drSelect": ("drCapture", "irSelect"), "drCapture": ("drShift", "drExit1"), "drShift": ("drShift", "drExit1"),
    "drExit1": ("drPause", "drUpdate"), "drPause": ("drPause", "drExit2"), "drExit2": ("drShift", "drUpdate"),
    "drUpdate": ("idle", "drSelect"),
    "irSelect": ("irCapture", "reset"), "irCapture": ("irShift", "irExit1"), "irShift": ("irShift", "irExit1"),
    "irExit1": ("irPause", "irUpdate"), "irPause": ("irPause", "irExit2"), "irExit2": ("irShift", "irUpdate"),
    "irUpdate": ("idle", "drSelect"),
}


class FakeTap:
    """The TAP state machine with an IDCODE (IR 1), a 32-bit scratch (IR 2) and a bypass bit (any other IR),
    clocked one (tdi, tms) at a time like the real thing: TDO is what the register shows before the rising edge."""

    def __init__(self, tdoStuck=None):
        self.resetIr = 1
        self.state, self.ir, self.user, self.tdoStuck = "reset", 1, 0, tdoStuck
        self.irShift, self.dr, self.bypass, self.visited = 0, 0, 0, []

    def length(self):
        return 32 if self.ir in (1, 2) else 1

    def captureDr(self):
        self.dr = IDCODE if self.ir == 1 else self.user if self.ir == 2 else 0

    def updateDr(self):
        if self.ir == 2:
            self.user = self.dr

    def clock(self, tdi, tms):
        tdo = 1
        if self.state == "drShift":
            tdo = self.dr & 1
        elif self.state == "irShift":
            tdo = self.irShift & 1
        if self.state == "drCapture":
            self.captureDr()
        elif self.state == "drShift":
            n = self.length()
            self.dr = (self.dr >> 1) | (tdi << (n - 1))
        elif self.state == "drUpdate":
            self.updateDr()
        elif self.state == "irCapture":
            self.irShift = 1
        elif self.state == "irShift":
            self.irShift = (self.irShift >> 1) | (tdi << 3)
        elif self.state == "irUpdate":
            self.ir = self.irShift
        self.state = NEXT[self.state][tms]
        if self.state == "reset":
            self.ir = self.resetIr
        self.visited.append(self.state)
        return self.tdoStuck if self.tdoStuck is not None else tdo


class FakeLink:
    """Stands in for Link: decodes the data frames into primitives and runs them on the TAP.

    `statuses` lists the acknowledge statuses to answer the frames with before the usual 0; a frame
    answered with a non-zero status has no effect, as on the FPGA."""

    def __init__(self, tap, statuses=()):
        self.tap, self.out, self.frames, self.statuses, self.lastStatus = tap, [], 0, list(statuses), 0

    def send(self, frame):
        self.frames += 1
        self.lastStatus = self.statuses.pop(0) if self.statuses else 0
        if self.lastStatus:
            return
        words = [int.from_bytes(frame[4 + 4 * i:8 + 4 * i], "little") for i in range(frame[3])]
        for command, pairs in zip(words[0::2], words[1::2]):
            bits = (command & 31) + 1
            samples = [self.tap.clock((pairs >> (2 * k)) & 1, (pairs >> (2 * k + 1)) & 1) for k in range(bits)]
            self.out.append(bitsToInt(samples) << (32 - bits))      # TDO bits fill the word from the top

    def expectAck(self, timeout=1.0, engine=0):
        return self.lastStatus

    def readWords(self, count, timeout=1.0):
        words, self.out = self.out[:count], self.out[count:]
        assert len(words) == count, "the fake TAP produced too few words"
        return words


class PioJtagTest(unittest.TestCase):
    def testPrimitiveWords(self):
        # 3 clocks: TDI 1,0,1 and TMS 0,1,1 -> pairs (tdi, tms) = (1,0) (0,1) (1,1) at bits 1:0, 3:2, 5:4
        self.assertEqual(primWords(Prim(3, 0b101, 0b110)), [2, 0b11_10_01])
        self.assertEqual(primWords(Prim(16, 0xFFFF, 0xFFFF)), [15, 0xFFFFFFFF])
        self.assertEqual(primWords(Prim(1, 0, 1)), [0, 2])

    def testClocksPackIntoPrimitivesOfSixteen(self):
        prims = toPrims([(1, 0)] * 40)
        self.assertEqual([p.bits for p in prims], [16, 16, 8])
        self.assertEqual(prims[2], Prim(8, 0xFF, 0))

    def testSampleBitsKeepsTheFirstSampleLowest(self):
        prims = [Prim(3, 0, 0), Prim(2, 0, 0)]
        # 3 samples 1,0,0 sit at the top of the word: bit 29; 2 samples 0,1 at bit 31
        self.assertEqual(sampleBits([1 << 29, 1 << 31], prims), [1, 0, 0, 0, 1])

    def testResetWalksToIdleFromAnywhere(self):
        for start in NEXT:
            tap = FakeTap()
            tap.state = start
            for tdi, tms in resetClocks():
                tap.clock(tdi, tms)
            self.assertEqual(tap.state, "idle", start)

    def testScansReturnToIdle(self):
        for instruction in (False, True):
            clocks, first = scanClocks(0x5, 4, instruction)
            tap = FakeTap()
            tap.state = "idle"
            for tdi, tms in clocks:
                tap.clock(tdi, tms)
            self.assertEqual(tap.state, "idle")
            self.assertEqual(tap.visited[first - 1], "irShift" if instruction else "drShift")   # shifting from clock `first`
            self.assertEqual(clocks[first + 3], (0, 1))                                           # TMS high on the last bit only
            self.assertEqual([tms for _, tms in clocks[first:first + 3]], [0, 0, 0])

    def testSwdToJtagSequenceEndsInIdleFromAnywhere(self):
        clocks = swdToJtagClocks()
        tms = [t for _, t in clocks]
        self.assertGreaterEqual(tms.index(0), 50)                     # at least 50 ones first
        self.assertEqual(sum((tms[51 + i]) << i for i in range(16)), 0xE73C)
        for start in NEXT:
            tap = FakeTap()
            tap.state = start
            for tdi, t in clocks:
                tap.clock(tdi, t)
            self.assertEqual(tap.state, "idle", start)

    def testScanRejectsZeroLength(self):
        with self.assertRaises(ValueError):
            scanClocks(0, 0, False)

    def testReadIdcode(self):
        link = FakeLink(FakeTap())
        self.assertEqual(readIdcode(link), IDCODE)

    def testStuckTdoIsReported(self):
        for stuck in (0, 1):
            with self.assertRaisesRegex(JtagError, "no IDCODE"):
                readIdcode(FakeLink(FakeTap(tdoStuck=stuck)))

    def testUserRegisterWritesAndReadsBack(self):
        tap = FakeTap()
        link = FakeLink(tap)
        reset(link)
        self.assertEqual(scan(link, 2, 4, True), 1)                  # Capture-IR loads 0001
        self.assertEqual(scan(link, 0xCAFEF00D, 32, False), 0)
        self.assertEqual(tap.user, 0xCAFEF00D)
        self.assertEqual(scan(link, 0x12345678, 32, False), 0xCAFEF00D)

    def testBypassDelaysByOneBit(self):
        link = FakeLink(FakeTap())
        reset(link)
        scan(link, 0xF, 4, True)
        self.assertEqual(scan(link, 0xA5, 8, False), 0x4A)

    def testLongScansSpanSeveralPrimitives(self):
        link = FakeLink(FakeTap())
        reset(link)
        scan(link, 2, 4, True)
        scan(link, 0xDEADBEEF, 32, False)
        self.assertEqual(scan(link, 0, 32, False), 0xDEADBEEF)
        self.assertGreater(link.frames, 3)

    def testGroupsFitAFrame(self):
        for group in groups(toPrims(idleClocks(500))):
            self.assertLessEqual(2 * len(group), DEFAULT_DATA_WORDS)

    def testDamagedFramesAreResentAndHaveNoEffect(self):
        link = FakeLink(FakeTap(), statuses=[1, 4, 6])             # bad checksum, timeout, FIFO full, then good
        self.assertEqual(readIdcode(link), IDCODE)

    def testAFrameThatKeepsFailingGivesUp(self):
        with self.assertRaisesRegex(LinkError, "bad checksum"):
            readIdcode(FakeLink(FakeTap(), statuses=[1] * 20))

    def testARefusedFrameThatIsNotDamageIsNotResent(self):
        link = FakeLink(FakeTap(), statuses=[5])                    # engine not running: resending cannot help
        with self.assertRaisesRegex(LinkError, "not running"):
            readIdcode(link)
        self.assertEqual(link.frames, 1)

    def testScriptRunsOnTheFakeTapAndMeetsItsExpectations(self):
        tap, samples = FakeTap(), []
        link = FakeLink(tap)
        expected = []
        offset = 0
        from PioJtag import exchange
        for clocks, scans in scriptPhases():
            samples += exchange(link, toPrims(clocks))
            expected += [(offset + first, length, value) for first, length, value in scans]
            offset += len(clocks)
        self.assertEqual(len(expected), 7)
        for first, length, value in expected:
            self.assertEqual(bitsToInt(samples[first:first + length]), value, f"scan at clock {first}")

    def testScriptFilesMatchTheirReceiveCounts(self):
        with tempfile.TemporaryDirectory() as tmp:
            count = writeScript(f"{tmp}/Jtag_")
            counts = [int(x) for x in Path(f"{tmp}/Jtag_rx.txt").read_text().split()]
            self.assertEqual(len(counts), count)
            clocks = sum(len(c) for c, _ in scriptPhases())
            self.assertEqual(sum(counts), sum(len(toPrims(c)) for c, _ in scriptPhases()))
            self.assertGreaterEqual(16 * sum(counts), clocks)
            lines = Path(f"{tmp}/Jtag_scan.txt").read_text().splitlines()
            self.assertEqual(len(lines), 7)
            self.assertEqual(lines[0].split(), ["9", "32", "1ba00477"])
            self.assertTrue(all(len(Path(f"{tmp}/Jtag_{i}.hex").read_text().split()) <= 4 + 4 * DEFAULT_DATA_WORDS + 1
                                for i in range(count)))


if __name__ == "__main__":
    unittest.main()
