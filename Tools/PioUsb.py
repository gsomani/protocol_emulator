#!/usr/bin/env python3
"""USB low-speed host through the FPGA's loaded UsbHost program (Pico/src/PioPrograms/UsbHost.pio).

  PioUsb.py load --port /dev/ttyUSB1                load the program: D+ is pad 1, D- pad 2
  PioUsb.py enumerate --port /dev/ttyUSB1           reset the bus, read the descriptors, set an address and a
                                                    configuration, then poll the interrupt endpoint
  PioUsb.py script --dry-run Build/Frames/Usb_      write the frames and expected words of the simulation script

The program is a symbol shifter, like Swd.pio: it sends 16 line symbols (J, K or SE0) per word and samples the answer.
Everything else is built here: SYNC, the NRZI coding and bit stuffing, the CRC5 of a token and the CRC16 of a data
packet, EOP, and the transactions (SETUP, IN, OUT, ACK) and control transfers made of them.

Limits of this design, stated plainly:
  * A primitive sends up to 15 data words (240 symbols): the engine's TX FIFO is 512 words of block RAM and a data frame
    carries up to 64. A SETUP or OUT token and its data packet therefore go out back to back in one primitive (8 idle
    symbols between them), and the device's answer (ACK, or data for an IN) is received by the same primitive. What stays
    slow is the host's ACK after a data packet from the device: it is a separate primitive, so it comes milliseconds
    late. The emulated device (Pico/src/bin/UsbDevicePio.rs) accepts that; a real low-speed device would resend.
  * The receiver samples at a fixed rate from the start of the device's SYNC, so a device whose clock is off by more than
    about 1 % (a cheap RC oscillator) would drift out of the bit over a long packet; a crystal-clocked device is fine.
"""

import argparse
import sys
import time
from dataclasses import dataclass

from PioFrame import CLOCK_HZ, LINK_BAUD, buildDataFrame, parseDataFrame, writeFrames
from PioLink import Link, LinkError, sendWithResend

# line symbols: bit 0 is D+, bit 1 is D-
J, K, SE0, SE1 = 0b10, 0b01, 0b00, 0b11
SYMBOLS_PER_WORD = 16
TIMEOUT_WORD = 0xFFFFFFFF                # sixteen SE1 symbols: what the program pushes when no answer starts
MAX_TX_WORDS = 15                      # data words one primitive sends (the 4-bit n of the command word)
MAX_RX_WORDS = 15                      # words one primitive receives (the 4-bit m)
ANSWER_WORDS = 8                       # what the host listens for after an IN token: a data packet of 8 bytes is 7 words
PACKET_GAP = 8                         # idle J symbols between two packets sent in one primitive (about 5 us)
BIT_CYCLES = 20                          # PIO cycles per low-speed bit (the programs): 1.5 Mbit/s at the core's 30 MHz with divider 1
USB_CYCLE_HZ = 1_500_000 * BIT_CYCLES    # the engine rate the programs need
CLK_DIV = CLOCK_HZ // USB_CYCLE_HZ       # 1: a whole number, no fractional divider
if CLK_DIV * USB_CYCLE_HZ != CLOCK_HZ:
    raise ValueError(f"the USB programs need an engine clock of {USB_CYCLE_HZ} Hz, a whole division of the core clock {CLOCK_HZ} Hz")
CLK_DIV_ARG = str(CLK_DIV)
PIO_HZ = CLOCK_HZ // CLK_DIV              # the engine's cycle rate: what the programs' cycle counts are counted in

# the pad pins of PioLoad.py for UsbHost.pio (D+ pad 1, D- pad 2; idle J on the output register, pins released)
LOAD_ARGS = (f"--clkDiv {CLK_DIV_ARG} --inBase 1 --jmpPin 1 --outBase 1 --outCount 2 --setBase 1 --setCount 2 "
             "--inShift right --outShift right --autoPush 32 --pinsOutInit 0x4 --pinsDirInit 0x0")

# packet identifiers (the 4-bit PID; the byte on the wire has the complement in its upper nibble)
PID_OUT, PID_IN, PID_SOF, PID_SETUP = 0b0001, 0b1001, 0b0101, 0b1101
PID_DATA0, PID_DATA1 = 0b0011, 0b1011
PID_ACK, PID_NAK, PID_STALL = 0b0010, 0b1010, 0b1110
PID_NAMES = {PID_OUT: "OUT", PID_IN: "IN", PID_SOF: "SOF", PID_SETUP: "SETUP", PID_DATA0: "DATA0",
             PID_DATA1: "DATA1", PID_ACK: "ACK", PID_NAK: "NAK", PID_STALL: "STALL"}

SYNC_BITS = [0, 0, 0, 0, 0, 0, 0, 1]


class UsbError(Exception):
    pass


class NoAnswerError(UsbError):
    """The device did not answer in time (a retry may help)."""


@dataclass(frozen=True)
class Packet:
    pid: int
    payload: bytes = b""

    def __str__(self):
        return f"{PID_NAMES.get(self.pid, hex(self.pid))} {self.payload.hex()}"


# ---------------------------------------------------------------------------- the line coding
def crc5(value, bits=11):
    """The CRC5 of a token's address and endpoint field (polynomial x^5 + x^2 + 1), complemented, in the bit order of the
    token's 16-bit field: it goes out most significant bit first while the field is sent least significant bit first, so
    the register is bit-reversed here."""
    crc = 0x1F
    for i in range(bits):
        feedback = ((crc >> 4) & 1) ^ ((value >> i) & 1)
        crc = (crc << 1) & 0x1F
        if feedback:
            crc ^= 0x05
    crc ^= 0x1F
    return int(f"{crc:05b}"[::-1], 2)


def crc16(data):
    """The CRC16 of a data packet (polynomial x^16 + x^15 + x^2 + 1, reflected), sent complemented, low byte first."""
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc ^ 0xFFFF


def bitsOf(data):
    """Bytes as bits, least significant first."""
    return [(byte >> i) & 1 for byte in data for i in range(8)]


def bytesOf(bits):
    return bytes(sum(bit << i for i, bit in enumerate(bits[b:b + 8])) for b in range(0, len(bits), 8))


def stuff(bits):
    """Inserts a 0 after every six 1s in a row."""
    out, ones = [], 0
    for bit in bits:
        out.append(bit)
        ones = ones + 1 if bit else 0
        if ones == 6:
            out.append(0)
            ones = 0
    return out


def unstuff(bits):
    """Removes the 0 after six 1s; a 1 there is a stuffing error."""
    out, ones, i = [], 0, 0
    while i < len(bits):
        bit = bits[i]
        out.append(bit)
        ones = ones + 1 if bit else 0
        i += 1
        if ones == 6 and i < len(bits):
            if bits[i] != 0:
                raise UsbError("bit stuffing error")
            i += 1
            ones = 0
    return out


def nrzi(bits, start=J):
    """A 0 toggles the line, a 1 keeps it, beginning from the idle level."""
    level, symbols = start, []
    for bit in bits:
        if not bit:
            level = K if level == J else J
        symbols.append(level)
    return symbols


def pidByte(pid):
    return pid | ((~pid & 0xF) << 4)


def encode(packet):
    """A packet as line symbols: SYNC, the NRZI-coded and bit-stuffed PID and payload, then EOP (SE0 SE0 J)."""
    bits = SYNC_BITS + bitsOf(bytes([pidByte(packet.pid)]) + packet.payload)
    return nrzi(stuff(bits)) + [SE0, SE0, J]


def decode(symbols):
    """The packet in sampled symbols that start at the first K of SYNC and run through EOP (anything after the first SE0
    is ignored). Raises UsbError for a bad SYNC, stuffing, PID or length."""
    end = next((i for i, s in enumerate(symbols) if s == SE0), None)
    if end is None:
        raise UsbError("no EOP in the symbols")
    level, bits = J, []
    for s in symbols[:end]:
        if s not in (J, K):
            raise UsbError("an invalid line state inside the packet")
        bits.append(1 if s == level else 0)
        level = s
    if bits[:8] != SYNC_BITS:
        raise UsbError("bad SYNC")
    body = unstuff(bits)[8:]
    if len(body) < 8 or len(body) % 8:
        raise UsbError(f"{len(body)} bit(s) after SYNC: not whole bytes")
    data = bytesOf(body)
    pid = data[0] & 0xF
    if (data[0] >> 4) != (~pid & 0xF):
        raise UsbError("bad PID check nibble")
    return Packet(pid, data[1:])


def tokenPacket(pid, address, endpoint):
    field = (address & 0x7F) | ((endpoint & 0xF) << 7)
    field |= crc5(field) << 11
    return Packet(pid, field.to_bytes(2, "little"))


def dataPacket(pid, data):
    return Packet(pid, bytes(data) + crc16(data).to_bytes(2, "little"))


def handshake(pid):
    return Packet(pid)


def tokenFields(packet):
    """(address, endpoint) of a token packet, its CRC5 checked."""
    if len(packet.payload) != 2:
        raise UsbError("a token carries 2 bytes")
    field = int.from_bytes(packet.payload, "little")
    if field >> 11 != crc5(field & 0x7FF):
        raise UsbError("bad CRC5")
    return field & 0x7F, (field >> 7) & 0xF


def dataBytes(packet):
    """The data of a DATA packet, its CRC16 checked."""
    if len(packet.payload) < 2:
        raise UsbError("a data packet carries at least the CRC")
    data, crc = packet.payload[:-2], int.from_bytes(packet.payload[-2:], "little")
    if crc != crc16(data):
        raise UsbError("bad CRC16")
    return data


# ---------------------------------------------------------------------------- symbols to words
def symbolsToWords(symbols, front=False):
    """Packs symbols (first in the low bits) into 32-bit words, 16 a word, padded with idle J: after the symbols for what the
    receiver samples, in front of them for what the host sends (front=True), so that the EOP ends on the end of the last
    word and the host releases the bus right then, not up to 15 bit times later, where the device's answer starts."""
    pad = [J] * (-len(symbols) % SYMBOLS_PER_WORD)
    padded = pad + list(symbols) if front else list(symbols) + pad
    return [sum(s << (2 * i) for i, s in enumerate(padded[w:w + SYMBOLS_PER_WORD])) for w in range(0, len(padded), SYMBOLS_PER_WORD)]


def wordsToSymbols(words):
    return [(word >> (2 * i)) & 3 for word in words for i in range(SYMBOLS_PER_WORD)]


def receiveFields(rxWords, timeoutUs):
    """Bits 7:4 (the words to receive) and 31:8 (the time-out in 2-cycle steps) of a command word, the same in UsbHost.pio and UsbHostNrziRx.pio."""
    if not 0 <= rxWords <= MAX_RX_WORDS:
        raise UsbError(f"a primitive receives at most {MAX_RX_WORDS} words")
    steps = round(timeoutUs * 1e-6 * PIO_HZ / 2)
    if not 0 <= steps < 1 << 24:
        raise UsbError("time-out out of range")
    return (rxWords << 4) | (steps << 8)


def commandWord(txWords, rxWords, timeoutUs):
    """The command word of UsbHost.pio: n data words to send, m words to receive, the time-out in 2-cycle steps."""
    if not 0 <= txWords <= MAX_TX_WORDS:
        raise UsbError(f"a primitive sends at most {MAX_TX_WORDS} words ({16 * MAX_TX_WORDS} symbols), not {txWords}")
    return txWords | receiveFields(rxWords, timeoutUs)


def sendWords(link, words):
    """One data frame of TX words, resent if it was damaged on the serial link."""
    sendWithResend(link, buildDataFrame(words), "USB primitives")


# ---------------------------------------------------------------------------- the host
class UsbHost:
    """Transactions on the bus, through a link to the FPGA (a Link, or a fake with the same send/expectAck/readWords)."""

    ANSWER_TIMEOUT_US = 250              # how long the host waits for an answer to start (a real host waits about 24 us)
    RESET_US = 12000
    attempts = 3                         # tries of a transaction that gets no answer, as a USB host makes
    retries = 0
    retryPackets = 0                     # packets sent again by retries and setup requests among them, for checks of the device's counters
    retrySetups = 0

    def __init__(self, link, log=None):
        self.link, self.log = link, log or (lambda text: None)

    readArgs = {}                        # what readWords is given besides the count (TwoEngineUsbHost: the receiver's engine)

    @staticmethod
    def packetList(packet):
        """What primitive() was given as a list: none, one packet, or a list of packets."""
        return [] if packet is None else packet if isinstance(packet, list) else [packet]

    def receive(self, rxWords):
        """Reads the rxWords words of an answer; returns it as a Packet, or None when the first word says the device was silent."""
        first = self.link.readWords(1, 5.0, **self.readArgs)
        if first[0] == TIMEOUT_WORD:
            return None
        received = first + (self.link.readWords(rxWords - 1, 5.0, **self.readArgs) if rxWords > 1 else [])
        return decode(wordsToSymbols(received))

    def primitive(self, packet, rxWords=0):
        """Sends one packet (a list of packets goes out back to back with PACKET_GAP idle symbols between them, a token
        and its data packet for one) or nothing, and receives the answer in the same primitive: returns the answer as a
        Packet, or None when the device did not answer in time (or when no answer was asked for)."""
        symbols = []
        for one in self.packetList(packet):
            symbols += ([J] * PACKET_GAP if symbols else []) + encode(one)
        words = symbolsToWords(symbols, front=True) if symbols else []
        sendWords(self.link, [commandWord(len(words), rxWords, self.ANSWER_TIMEOUT_US)] + words)
        return self.receive(rxWords) if rxWords else None

    def reset(self):
        """SE0 for 12 ms. The line is held by starving the sender: it is told to send 7 words, gets 1 (SE0) and holds that
        symbol until the other 6 arrive; the last of them is idle J."""
        link = self.link
        sendWords(link, [commandWord(7, 0, 0)] + [0x00000000])
        time.sleep(self.RESET_US / 1e6)
        sendWords(link, [0x00000000] * 5 + [0xAAAAAAAA])

    def token(self, pid, address, endpoint):
        self.primitive(tokenPacket(pid, address, endpoint))

    def retried(self, what, transaction, packets=0, setups=0):
        """Runs a transaction again when the device does not answer, up to `attempts` times in all, as a USB host does.
        `packets` and `setups` say what one attempt sends the device (packets, and setup requests among them): the device
        counts a late answer's transaction as well, so a check of its counters adds them for every retry."""
        for attempt in range(self.attempts):
            try:
                return transaction()
            except NoAnswerError:
                self.retries += 1
                self.retryPackets += packets
                self.retrySetups += setups
                self.log(f"{what}: no answer (attempt {attempt + 1} of {self.attempts})")
        raise NoAnswerError(f"{what}: no answer after {self.attempts} attempts")

    def expect(self, packet, pid, what):
        if packet is None:
            raise NoAnswerError(f"{what}: no answer")
        if packet.pid != pid:
            raise UsbError(f"{what}: expected {PID_NAMES[pid]}, got {packet}")
        return packet

    def setup(self, address, request):
        """The SETUP stage: the token, then the 8 request bytes in a DATA0 packet, which the device acknowledges."""
        def transaction():
            self.expect(self.primitive([tokenPacket(PID_SETUP, address, 0), dataPacket(PID_DATA0, request)], 2), PID_ACK, "SETUP")
        self.retried("SETUP", transaction, packets=2, setups=1)

    def inData(self, address, endpoint, toggle, what="IN"):
        """An IN token and the data packet the device answers with, acknowledged: returns the data. The DATA PID must
        be DATA0 or DATA1 as the toggle says."""
        def transaction():
            answer = self.primitive(tokenPacket(PID_IN, address, endpoint), ANSWER_WORDS)
            if answer is None:
                raise NoAnswerError(f"{what}: no answer")
            if answer.pid == PID_NAK:
                return None
            self.expect(answer, PID_DATA1 if toggle else PID_DATA0, what)
            data = dataBytes(answer)
            self.primitive(handshake(PID_ACK))
            return data
        return self.retried(what, transaction, packets=1)

    def controlRead(self, address, request, length):
        """A control transfer with a data stage from the device: SETUP, IN stages of at most 8 bytes, a zero-length OUT."""
        self.setup(address, request)
        data, toggle = b"", 1
        while len(data) < length:
            chunk = self.inData(address, 0, toggle, "control IN")
            if chunk is None:
                raise UsbError("control IN: the device answered NAK")
            data += chunk
            toggle ^= 1
            if len(chunk) < 8:
                break
        def status():
            self.expect(self.primitive([tokenPacket(PID_OUT, address, 0), dataPacket(PID_DATA1, b"")], 2), PID_ACK, "control status")
        self.retried("control status", status, packets=2)
        return data[:length]

    def controlNoData(self, address, request):
        """A control transfer without a data stage: SETUP, then a zero-length IN as the status."""
        self.setup(address, request)
        chunk = self.inData(address, 0, 1, "control status")
        if chunk is None or chunk:
            raise UsbError("control status: expected an empty DATA1")

    def getDescriptor(self, address, kind, index, length):
        request = bytes([0x80, 0x06, index, kind, 0, 0]) + length.to_bytes(2, "little")
        return self.controlRead(address, request, length)

    def setAddress(self, address, newAddress):
        self.controlNoData(address, bytes([0x00, 0x05, newAddress, 0, 0, 0, 0, 0]))

    def setConfiguration(self, address, configuration):
        self.controlNoData(address, bytes([0x00, 0x09, configuration, 0, 0, 0, 0, 0]))

    def enumerate(self, newAddress=5, polls=4):
        """What an operating system does: reset, the first 8 bytes of the device descriptor at address 0, reset,
        SET_ADDRESS, the whole device and configuration descriptors, SET_CONFIGURATION, then polls of endpoint 1.
        Returns a dict of what it found."""
        found = {}
        self.reset()
        time.sleep(0.01)
        found["deviceHead"] = self.getDescriptor(0, 1, 0, 8)
        self.log(f"device descriptor (first 8 bytes): {found['deviceHead'].hex()}")
        self.setAddress(0, newAddress)
        found["address"] = newAddress
        found["device"] = self.getDescriptor(newAddress, 1, 0, 18)
        self.log(f"device descriptor: {found['device'].hex()}")
        head = self.getDescriptor(newAddress, 2, 0, 9)
        found["config"] = self.getDescriptor(newAddress, 2, 0, int.from_bytes(head[2:4], "little"))
        self.log(f"configuration descriptor: {found['config'].hex()}")
        self.setConfiguration(newAddress, 1)
        found["reports"], toggle = [], 0
        for _ in range(polls):
            report = self.inData(newAddress, 1, toggle, "poll")
            found["reports"].append(report)
            self.log(f"interrupt IN report: {report.hex() if report is not None else 'NAK'}")
            if report is not None:              # a NAK carried no data packet: the next one has the same PID
                toggle ^= 1
        return found


# ---------------------------------------------------------------------------- the simulation script
class RecordingLink:
    """A link that stands in for the FPGA and the device (UsbDeviceModel): it records every data frame the host sends
    and every word the engine would return, so the script of a simulation can be written from a real run of the host."""

    busModel = None                      # the model of the program(s) and the wire: UsbDeviceModel.BusModel (UsbHost.pio) unless set

    def __init__(self, device):
        from UsbDeviceModel import BusModel
        self.bus = (self.busModel or BusModel)(device)
        self.frames, self.rxPerFrame, self.expected, self.queue = [], [], [], []
        self.status = 0

    def send(self, frame):
        words = parseDataFrame(frame)
        self.frames.append(frame)
        before = len(self.expected)
        self.expected += self.bus.feed(words)
        self.rxPerFrame.append(len(self.expected) - before)
        self.queue += self.expected[before:]

    def expectAck(self, timeout=1.0, engine=0):
        return 0

    def readWords(self, count, timeout=1.0):
        taken, self.queue = self.queue[:count], self.queue[count:]
        assert len(taken) == count, "the model produced too few words"
        return taken


def writeScript(prefix):
    """Runs the host against the model and writes <prefix><n>.hex (the data frames), <prefix>rx.txt (the RX words after each
    frame) and <prefix>exp.txt (every RX word the engine must return, in order), for the simulation testbench."""
    from UsbDeviceModel import UsbDevice
    link = RecordingLink(UsbDevice())
    host = UsbHost(link)
    host.RESET_US = 0                    # the testbench waits in simulated time; no wall-clock wait here
    host.enumerate(polls=3)
    return writeRecording(prefix, link)


def writeRecording(prefix, link):
    """Writes what a RecordingLink saw: <prefix><n>.hex (the data frames), <prefix>rx.txt (the RX words after each frame) and
    <prefix>exp.txt (every RX word the engine must return, in order); returns the number of frames."""
    from pathlib import Path
    writeFrames(prefix, link.frames)
    Path(f"{prefix}rx.txt").write_text("".join(f"{n}\n" for n in link.rxPerFrame))
    Path(f"{prefix}exp.txt").write_text("".join(f"{w:08x}\n" for w in link.expected))
    return len(link.frames)


def buildParser():
    parser = argparse.ArgumentParser(description="USB low-speed host through the FPGA")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p):
        p.add_argument("--port", required=True, help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=LINK_BAUD)

    common(sub.add_parser("load", help="load UsbHost.pio"))
    p = sub.add_parser("enumerate", help="enumerate the device and poll endpoint 1")
    common(p)
    p.add_argument("--polls", type=int, default=4)
    p = sub.add_parser("script", help="write the simulation frames")
    p.add_argument("--dry-run", required=True, metavar="PREFIX")
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "script":
        print(f"wrote {writeScript(args.dry_run)} frame(s) to {args.dry_run}*.hex, rx.txt and exp.txt")
        return 0
    try:
        if args.command == "load":
            from PicoSupport import loadProgram
            loadProgram("UsbHost.pio", args.port, LOAD_ARGS, baud=args.baud)
            print("loaded UsbHost.pio: D+ on pad 1, D- on pad 2")
            return 0
        with Link.open(args.port, args.baud) as link:
            found = UsbHost(link, print).enumerate(polls=args.polls)
            print(f"enumerated: address {found['address']}, {len(found['reports'])} report(s)")
    except (LinkError, UsbError) as error:
        sys.exit(f"error: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
