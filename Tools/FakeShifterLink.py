"""What the fake links of the shifter-primitive tests (PioJtagTest.py, PioSwdTest.py) have in common: answering frames
with acknowledge statuses and handing out the RX words the fake device produced."""

from PioFrame import parseDataFrame


class FakeShifterLink:
    """Stands in for Link: decodes the data frames into primitives and runs them (runWords, in a subclass) on a fake device.

    `statuses` lists the acknowledge statuses to answer the frames with before the usual 0; a frame
    answered with a non-zero status has no effect, as on the FPGA."""

    deviceName = "device"

    def __init__(self, statuses=()):
        self.out, self.frames, self.statuses, self.lastStatus = [], 0, list(statuses), 0

    def runWords(self, words):
        """Runs the TX words of one data frame, appending the RX words to self.out."""
        raise NotImplementedError

    def send(self, frame):
        self.frames += 1
        self.lastStatus = self.statuses.pop(0) if self.statuses else 0
        if self.lastStatus:
            return
        self.runWords(parseDataFrame(frame))

    def expectAck(self, timeout=1.0, engine=0):
        return self.lastStatus

    def expectOk(self, what, timeout=1.0):
        pass

    def readWords(self, count, timeout=1.0):
        words, self.out = self.out[:count], self.out[count:]
        assert len(words) == count, f"the fake {self.deviceName} produced too few words"
        return words
