"""Serial link to the FPGA loader: sends frames, reads acknowledgements and data."""

import time

from PioFrame import RESP_ACK, RESP_DATA, STATUS_NAMES, parseResponses


class LinkError(Exception):
    pass


class Link:
    """Wraps a pyserial port (or any object with read/write) for the frame protocol."""

    def __init__(self, port):
        self.port = port
        self.buffer = b""
        self.frames = []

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

    def expectAck(self, timeout=1.0):
        """Waits for an acknowledgement and returns its status code."""
        frame = self.nextFrame(timeout)
        if frame is None:
            raise LinkError("no acknowledgement (is the bitstream loaded and the right port open?)")
        if frame[0] != RESP_ACK:
            raise LinkError(f"expected an acknowledgement, got frame type {frame[0]:02x}")
        return frame[1][0]

    def expectOk(self, what, timeout=1.0):
        status = self.expectAck(timeout)
        if status != 0:
            raise LinkError(f"{what} refused: {STATUS_NAMES.get(status, status)}")

    def readWords(self, count, timeout=1.0):
        """Reads RX data frames until `count` words have arrived."""
        words = []
        while len(words) < count:
            frame = self.nextFrame(timeout)
            if frame is None:
                raise LinkError(f"timeout: got {len(words)} of {count} word(s) from the engine")
            if frame[0] == RESP_DATA:
                words += frame[1]
        return words
