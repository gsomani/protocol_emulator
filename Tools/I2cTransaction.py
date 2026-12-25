"""I2C transactions as FIFO words for the I2c program, and how to run them over the serial link.

Used by PioI2c.py (the command line) and PioI2cTest.py. The program takes one 16-bit record
per FIFO word, left-justified (record << 16):
  | 15:10 | 9     | 8:1  | 0   |
  | Instr | Final | Data | NAK |
Instr = n > 0 means "the next n + 1 words are instructions"; start, stop and repeated
start are built that way from four set-pindirs instructions that drive SCL (side-set)
and SDA (set pindirs 0 = pull low, 1 = release) with a delay of 7. Every byte put on
the bus also comes back as one RX word (autopush 8), so a write returns its own
bytes as seen on SDA: run() checks them against what was sent. Each transaction ends with a
marker: an EXEC'd `in null, 8` that pushes a zero word once everything before it has run. A NAK
makes the program halt (IRQ 0) before it, so a missing marker means "no acknowledge".
"""

import random
import time

from PioFrame import DEFAULT_DATA_WORDS, STATUS_NAMES, buildDataFrame
from PioLink import RESEND_STATUSES, LinkError

# set pindirs, <sda> side <scl> [7]  (side-set: enable bit 12, value bit 11, delay 10:8)
SC0_SD0, SC0_SD1, SC1_SD0, SC1_SD1 = 0xF780, 0xF781, 0xFF80, 0xFF81
ICOUNT_LSB, FINAL_LSB, DATA_LSB, NAK_LSB = 10, 9, 1, 0
IN_NULL_8 = 0x4068      # in null, 8: with autopush 8 it pushes a zero word
NOP = 0xA042            # mov y, y (an escape needs at least two instructions)


class I2cError(Exception):
    pass


def toWord(record):
    """A 16-bit record as the FIFO word the program expects (left-justified)."""
    return record << 16


def escape(instructions):
    """The escape record plus the instructions it announces."""
    return [toWord((len(instructions) - 1) << ICOUNT_LSB)] + [toWord(i) for i in instructions]


def startWords():
    return escape([SC1_SD0, SC0_SD0])


def stopWords():
    return escape([SC0_SD0, SC1_SD0, SC1_SD1])


def endMarkerWords():
    """EXEC'd `in null, 8`: pushes a zero word, but only once everything before it has run."""
    return escape([NOP, IN_NULL_8])


def repStartWords():
    return escape([SC0_SD1, SC1_SD1, SC1_SD0, SC0_SD0])


def addressWord(address, read):
    """Address byte; the program halts on a NAK (Final = 0)."""
    return toWord((((address << 1) | int(read)) << DATA_LSB) | (1 << NAK_LSB))


def writeByteWord(value, final):
    return toWord((value << DATA_LSB) | (int(final) << FINAL_LSB) | (1 << NAK_LSB))


def readByteWord(last):
    """All-ones data releases SDA; the last byte is answered with a NAK."""
    return toWord((0xFF << DATA_LSB) | ((1 << FINAL_LSB) | (1 << NAK_LSB) if last else 0))


class Transaction:
    """The TX words of one transaction and the bytes it should echo and read."""

    def __init__(self):
        self.words = []
        self.sent = []          # bytes put on the bus by the master, in order (echoed back as RX words)
        self.reads = []         # indexes into the RX words where read data lands

    def start(self):
        self.words += startWords()

    def repStart(self):
        self.words += repStartWords()

    def stop(self):
        self.words += stopWords()

    def address(self, address, read):
        if not 0 <= address <= 0x7F:
            raise ValueError(f"I2C address {address:#x} is not 7 bits")
        self.words.append(addressWord(address, read))
        self.sent.append((address << 1) | int(read))

    def write(self, data):
        for i, value in enumerate(data):
            self.words.append(writeByteWord(value, i == len(data) - 1))
            self.sent.append(value)

    def read(self, count):
        for i in range(count):
            self.words.append(readByteWord(i == count - 1))
            self.sent.append(None)          # echo of a read is the slave's data
            self.reads.append(len(self.sent) - 1)

    def end(self):
        """Adds the end marker. The echo of an address byte arrives before its ACK slot, so
        a NAK cannot be seen from the echoes; the program halts instead and the marker
        word never arrives."""
        self.words += endMarkerWords()
        self.sent.append(0x00)
        return self

    @property
    def rxCount(self):
        return len(self.sent)


def writeTransaction(address, data, stop=True):
    t = Transaction()
    t.start()
    t.address(address, False)
    t.write(data)
    if stop:
        t.stop()
    return t.end()


def readTransaction(address, count, stop=True):
    t = Transaction()
    t.start()
    t.address(address, True)
    t.read(count)
    if stop:
        t.stop()
    return t.end()


def writeReadTransaction(address, data, count):
    t = Transaction()
    t.start()
    t.address(address, False)
    t.write(data)
    t.repStart()
    t.address(address, True)
    t.read(count)
    t.stop()
    return t.end()


def probeTransaction(address):
    t = Transaction()
    t.start()
    t.address(address, False)
    t.stop()
    return t.end()


def chunks(words):
    return [words[i:i + DEFAULT_DATA_WORDS] for i in range(0, len(words), DEFAULT_DATA_WORDS)]


def sendWords(link, words, retries=40, pause=0.01):
    """Sends words in FIFO-sized frames. A frame with a status in RESEND_STATUSES had no effect (damaged on the serial
    link, or the TX FIFO too full) and is sent again; any other raises LinkError with the status name."""
    for chunk in chunks(words):
        for attempt in range(retries):
            link.send(buildDataFrame(chunk))
            status = link.expectAck()
            if status == 0:
                break
            if status not in RESEND_STATUSES:
                raise LinkError(f"data frame refused: {STATUS_NAMES.get(status, status)}")
            time.sleep(pause)
        else:
            if status == 6:
                raise LinkError("the TX FIFO stayed full: the engine is not consuming (halted by a NAK?)")
            raise LinkError(f"data frame refused {retries} times: {STATUS_NAMES.get(status, status)}")


def run(link, transaction, timeout=2.0):
    """Runs a transaction; returns the bytes it read."""
    sendWords(link, transaction.words)
    try:
        rx = [w & 0xFF for w in link.readWords(transaction.rxCount, timeout)]
    except LinkError as error:
        raise I2cError(f"no acknowledge or no device: {error}") from None
    for i, expected in enumerate(transaction.sent):
        if expected is not None and rx[i] != expected:
            raise I2cError(f"bus error: sent {expected:02x} but SDA read {rx[i]:02x} (byte {i})")
    return bytes(rx[i] for i in transaction.reads)


def runProbe(link, address):
    """True when a device acknowledges its address (the program halts on a NAK)."""
    try:
        run(link, probeTransaction(address), timeout=0.5)
        return True
    except I2cError:
        return False


def roundTrip(link, address, register, count, seed=1):
    """Writes `count` random bytes to a register-file device and reads them back.

    Returns (sent, received); the device must keep what was written (a register
    EEPROM or the Pico's I2cSlaveRegisters)."""
    rng = random.Random(seed)
    sent = bytes(rng.randrange(256) for _ in range(count))
    run(link, writeTransaction(address, bytes([register]) + sent))
    received = run(link, writeReadTransaction(address, bytes([register]), count))
    return sent, received
