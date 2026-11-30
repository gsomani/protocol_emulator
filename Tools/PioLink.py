"""Serial link to the FPGA loader: sends frames, reads acknowledgements and data."""

import time

from PioFrame import ENGINE_BIT, ENGINES, RESP_ACK, RESP_DATA, STATUS_NAMES, parseResponses


class LinkError(Exception):
    pass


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

    @property
    def words(self):
        """The waiting RX words of engine 0."""
        return self.rxWords[0]

    @words.setter
    def words(self, value):
        self.rxWords[0] = value

    @classmethod
    def open(cls, portName, baud=115200):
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
            elif time.monotonic() >= deadline:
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
        """Waits for an acknowledgement of the engine and returns its status code.

        RX data frames that arrive first (words an engine produced for an earlier
        frame) are kept for readWords."""
        while not self.acks[engine]:
            frame = self.nextFrame(timeout)
            if frame is None:
                raise LinkError("no acknowledgement (is the bitstream loaded and the right port open?)")
            self.sort(frame)
        return self.acks[engine].pop(0)

    def expectOk(self, what, timeout=1.0, engine=0):
        status = self.expectAck(timeout, engine)
        if status != 0:
            raise LinkError(f"{what} refused: {STATUS_NAMES.get(status, status)}")

    def readWords(self, count, timeout=1.0, engine=0):
        """Reads RX data frames until `count` words of the engine have arrived."""
        words, self.rxWords[engine] = self.rxWords[engine][:count], self.rxWords[engine][count:]
        while len(words) < count:
            frame = self.nextFrame(timeout)
            if frame is None:
                raise LinkError(f"timeout: got {len(words)} of {count} word(s) from the engine")
            self.sort(frame)
            take = self.rxWords[engine][:count - len(words)]
            words += take
            self.rxWords[engine] = self.rxWords[engine][len(take):]
        return words
