"""Serial link to the FPGA loader: sends frames, reads acknowledgements and data."""

import time

from PioFrame import ENGINE_BIT, ENGINES, LINK_BAUD, RESP_ACK, RESP_DATA, STATUS_NAMES, buildDataFrame, parseResponses


class LinkError(Exception):
    pass


# frame statuses worth resending: 1 bad checksum, 4 timeout (the frame was damaged on the serial link and had
# no effect), 6 TX FIFO too full (the engine is still working through the last frame)
RESEND_STATUSES = {1, 4, 6}
RESEND_ATTEMPTS = 8


def sendWithResend(link, frame, what, timeout=1.0, engine=0):
    """Sends a frame until the engine acknowledges it with status 0. A status in RESEND_STATUSES means the frame had no
    effect, so it is sent again (up to RESEND_ATTEMPTS times); any other raises LinkError("<what> refused: ...")."""
    for attempt in range(RESEND_ATTEMPTS):
        link.send(frame)
        status = link.expectAck(timeout, engine)
        if status == 0:
            return
        if status not in RESEND_STATUSES or attempt == RESEND_ATTEMPTS - 1:
            raise LinkError(f"{what} refused: {STATUS_NAMES.get(status, status)}")
        time.sleep(0.01)            # a damaged frame had no effect on the target: send it again


def exchangeGroups(link, groups, primWords, rxCount, what, timeout=2.0):
    """Runs groups of shifter primitives; returns the RX words, in order. Each group goes out as one data frame (the
    words of its primitives, `primWords(p)`) and its `rxCount(group)` RX words are read before the next group is sent,
    so the RX FIFO cannot fill up and stop the program. `what` names the frames in a refusal."""
    words = []
    for group in groups:
        sendWithResend(link, buildDataFrame([w for p in group for w in primWords(p)]), what)
        words += link.readWords(rxCount(group), timeout)
    return words


class Link:
    """Wraps a pyserial port (or any object with read/write) for the frame protocol. The loader has two engines
    (ENGINES); what comes back from each is kept apart, so a program of one can be waited for while the other runs:
    expectAck, expectOk and readWords take `engine` (0 by default, as before)."""

    def __init__(self, port):
        self.port = port
        self.buffer = b""
        self.frames = []
        self.rxWords = [[] for _ in range(ENGINES)]       # RX words that arrived while waiting for something else, per engine
        self.acks = [[] for _ in range(ENGINES)]          # acknowledgements that arrived early, per engine

    @classmethod
    def open(cls, portName, baud=LINK_BAUD):
        try:
            import serial
        except ImportError:
            raise LinkError("pyserial is required: pip install pyserial")
        try:
            return cls(serial.serial_for_url(portName, baudrate=baud, timeout=0.05))
        except (serial.SerialException, OSError) as error:
            raise LinkError(f"cannot open {portName}: {error}")

    def close(self):
        self.port.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def send(self, frame):
        self.port.write(frame)
        if hasattr(self.port, "flush"):
            self.port.flush()

    def nextFrame(self, timeout):
        """Next (type, payload) from the FPGA, or None after `timeout` seconds."""
        deadline = time.monotonic() + timeout
        while not self.frames:
            chunk = self.port.read(256)
            if chunk:
                found, self.buffer = parseResponses(self.buffer + chunk)
                self.frames += found
            if not self.frames and time.monotonic() >= deadline:
                return None
        return self.frames.pop(0)

    def sort(self, frame):
        """Files a frame under its engine: words in rxWords, a status in acks."""
        engine, kind = (frame[0] & ENGINE_BIT) // ENGINE_BIT, frame[0] & ~ENGINE_BIT
        if kind == RESP_DATA:
            self.rxWords[engine] += frame[1]
        elif kind == RESP_ACK:
            self.acks[engine].append(frame[1][0])
        else:
            raise LinkError(f"expected an acknowledgement, got frame type {frame[0]:02x}")

    def expectAck(self, timeout=1.0, engine=0):
        """Waits up to `timeout` seconds for an acknowledgement of the engine and returns its status code.

        RX data frames that arrive first (words an engine produced for an earlier
        frame) are kept for readWords."""
        deadline = time.monotonic() + timeout
        while not self.acks[engine]:
            frame = self.nextFrame(max(0.0, deadline - time.monotonic()))
            if frame is not None:
                self.sort(frame)
            # frames already received are looked at even after the deadline
            if not self.acks[engine] and (frame is None or (not self.frames and time.monotonic() >= deadline)):
                raise LinkError("no acknowledgement (is the bitstream loaded and the right port open?)")
        return self.acks[engine].pop(0)

    def expectOk(self, what, timeout=1.0, engine=0):
        status = self.expectAck(timeout, engine)
        if status != 0:
            raise LinkError(f"{what} refused: {STATUS_NAMES.get(status, status)}")

    def readWords(self, count, timeout=1.0, engine=0):
        """Reads RX data frames until `count` words of the engine have arrived; gives up when none has for `timeout` seconds."""
        words, self.rxWords[engine] = self.rxWords[engine][:count], self.rxWords[engine][count:]
        deadline = time.monotonic() + timeout
        while len(words) < count:
            frame = self.nextFrame(max(0.0, deadline - time.monotonic()))
            if frame is not None:
                self.sort(frame)
            take = self.rxWords[engine][:count - len(words)]
            words += take
            self.rxWords[engine] = self.rxWords[engine][len(take):]
            if take:                                # progress: the timeout starts again
                deadline = time.monotonic() + timeout
            if len(words) < count and (frame is None or (not self.frames and time.monotonic() >= deadline)):
                raise LinkError(f"timeout: got {len(words)} of {count} word(s) from the engine")
        return words
