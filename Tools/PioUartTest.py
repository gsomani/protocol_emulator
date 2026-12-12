#!/usr/bin/env python3
"""Unit tests for PioUart.py (run: python3 Tools/PioUartTest.py)."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from PioFrame import DEFAULT_DATA_WORDS, parseDataFrame
from PioLink import LinkError
from PioUart import (
    SIM_TX_BYTES,
    checkStream,
    loadArgsRx,
    loadArgsTx,
    nextCharacter,
    receiveBytes,
    sendBytes,
    testBytes,
    testFrame,
    uartClkDiv,
    writeScript,
)


class FakeLink:
    def __init__(self, words=(), statuses=()):
        self.words, self.statuses, self.frames, self.engines = list(words), list(statuses), [], []

    def send(self, frame):
        self.frames.append(frame)

    def expectAck(self, timeout=1.0, engine=0):
        self.engines.append(engine)
        return self.statuses.pop(0) if self.statuses else 0

    def readWords(self, count, timeout=1.0, engine=0):
        assert len(self.words) >= count
        taken, self.words = self.words[:count], self.words[count:]
        return taken


class PioUartTest(unittest.TestCase):
    def testSendingThroughEngine1UsesItsFrameTypeAndItsAcknowledgements(self):
        link = FakeLink()
        sendBytes(link, bytes([1, 2, 3]), engine=1)
        self.assertEqual([frame[2] for frame in link.frames], [0x12])
        self.assertEqual(link.engines, [1])

    def testDividerIsExactAt27MHzAnd115200(self):
        self.assertEqual(uartClkDiv(), 29.296875)
        self.assertEqual(uartClkDiv() * 256, 7500)            # a whole number of 1/256ths: the loader's 16.8 divider holds it

    def testLoadArgsPutTheUartOnItsPads(self):
        rx, tx = loadArgsRx().split(), loadArgsTx().split()
        value = lambda args, name: args[args.index(name) + 1]
        self.assertEqual((value(rx, "--inBase"), value(rx, "--jmpPin"), value(rx, "--pinsDirInit")), ("0", "0", "0x0"))
        self.assertEqual((value(tx, "--setBase"), value(tx, "--outBase"), value(tx, "--pinsOutInit"), value(tx, "--pinsDirInit")),
                         ("1", "1", "0x2", "0x2"))                  # driven high (idle) on pad 1
        self.assertEqual(value(rx, "--clkDiv"), "29.296875")

    def testMakefileUsesTheSameLoadSettings(self):
        # the simulation's load frames are built from the Makefile's strings: they must be what the board test loads
        # (the divider is $(uartClkDiv): the FPGA's value here, the ASIC's checked below)
        makefile = (Path(__file__).resolve().parent.parent / "Makefile").read_text()
        divs = [l.split(":=", 1)[1].split("#")[0].strip() for l in makefile.splitlines() if l.startswith("uartClkDiv ")]
        asicDiv, fpgaDiv = divs                       # ifeq ($(target),asic) comes first
        for name, expected in (("uartRxLoadArgs", loadArgsRx()), ("uartTxLoadArgs", loadArgsTx())):
            line = next(l for l in makefile.splitlines() if l.startswith(f"{name} :="))
            self.assertEqual(line.split(":=", 1)[1].replace("$(uartClkDiv)", fpgaDiv).split(), expected.split(), name)
        # the ASIC's divider: 115200 baud at 30 MHz, to the 1/256 of the divider's fraction
        self.assertEqual(float(asicDiv), round(uartClkDiv(30_000_000) * 256) / 256)

    def testTestFramesFollowTheBoardPattern(self):
        self.assertEqual(testFrame(0), bytes([0x41, 0x55, 0x20, 0x7E]))
        self.assertEqual(testFrame(94), bytes([0x41, 0x55, 0x7E, 0x20]))
        self.assertEqual(testFrame(95), testFrame(0))              # 95 printable characters
        self.assertEqual(nextCharacter(0x7E), 0x20)

    def testAGoodStreamIsAccepted(self):
        data = testBytes(0, 100)
        self.assertEqual(checkStream(data), (100, []))

    def testAStreamThatStartsInTheMiddleOfAFrame(self):
        data = testBytes(10, 20)[3:]                                # the last byte of a frame, then whole frames
        frames, problems = checkStream(data)
        self.assertEqual((frames, problems), (19, []))

    def testALostByteIsReported(self):
        data = bytearray(testBytes(0, 10))
        del data[18]                                               # one byte of frame 4
        frames, problems = checkStream(bytes(data))
        self.assertGreater(len(problems), 0)

    def testALostFrameIsReported(self):
        data = testBytes(0, 3) + testBytes(4, 3)                   # frame 3 is missing
        frames, problems = checkStream(data)
        self.assertEqual(frames, 6)
        self.assertEqual(len(problems), 1)
        self.assertIn("lost or repeated", problems[0])

    def testADamagedMirrorByteIsReported(self):
        data = bytearray(testBytes(0, 5))
        data[11] ^= 0x01
        self.assertEqual(len(checkStream(bytes(data))[1]), 1)

    def testNoFrameAtAll(self):
        self.assertEqual(checkStream(b"\x00\xff\x12")[0], 0)

    def testReceiveBytesTakesTheTopByteOfEachWord(self):
        self.assertEqual(receiveBytes(FakeLink([0x41000000, 0x55000000, 0xFF000000, 0x00000000]), 4), bytes([0x41, 0x55, 0xFF, 0x00]))

    def testSendBytesGroupsIntoFrames(self):
        link = FakeLink()
        sendBytes(link, bytes(range(20)))
        self.assertEqual(len(link.frames), 3)                      # 8 + 8 + 4 words
        self.assertTrue(all(frame[3] <= DEFAULT_DATA_WORDS for frame in link.frames))
        words = [int.from_bytes(f[4 + 4 * i:8 + 4 * i], "little") for f in link.frames for i in range(f[3])]
        self.assertEqual(words, list(range(20)))                   # one byte per word, in the low 8 bits

    def testDamagedFramesAreResent(self):
        link = FakeLink(statuses=[1, 6, 0])
        sendBytes(link, b"\x41")
        self.assertEqual(len(link.frames), 3)

    def testARefusedFrameIsNotResent(self):
        with self.assertRaisesRegex(LinkError, "not running"):
            sendBytes(FakeLink(statuses=[5]), b"\x41")

    def testScriptFileHoldsTheSimulationBytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            writeScript(f"{tmp}/Uart_")
            frame = bytes(int(x, 16) for x in Path(f"{tmp}/Uart_tx.hex").read_text().split())
            words = parseDataFrame(frame)
            self.assertEqual(bytes(words), SIM_TX_BYTES)


if __name__ == "__main__":
    unittest.main()
