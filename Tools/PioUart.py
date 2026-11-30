#!/usr/bin/env python3
"""A UART through the FPGA's loadable engine (Pico/src/PioPrograms/UartRx.pio and UartTx.pio).

  PioUart.py load rx --port /dev/ttyUSB1              load the receiver: pad 0 is the FPGA's RX pin
  PioUart.py load tx --port /dev/ttyUSB1              load the transmitter: pad 1 is the FPGA's TX pin
  PioUart.py receive 40 --port /dev/ttyUSB1           print the next 40 bytes the receiver gets (hex)
  PioUart.py send 4155207e --port /dev/ttyUSB1        send these bytes (hex) with the transmitter loaded
  PioUart.py script --dry-run Build/Frames/Uart_      write the data frame of the simulation script

An engine has one state machine, so it is a receiver or a transmitter, not both at once. The loader has two engines
(--engine 0 or 1, sharing the pads): the transmitter on one and the receiver on the other make a full-duplex UART on pads 0 and 1
(UartPicoCheck.py --duplex runs both against the Pico at the same time; without it, the two halves one after the other). Everything the receiver gets arrives at
the laptop as RX words (the byte is in bits 31:24 of the word); a byte for the transmitter is a TX word (the byte is in
the low 8 bits). 8N1, 115200 baud: a bit is 8 PIO cycles, so the divider is the clock / (8 * baud).

The test traffic is the Pico's (Board.rs testFrame): frames of 4 bytes, 'A', 'U', a printable character c that goes up by one
from frame to frame and wraps from '~' to ' ', and 0x9E - c (the mirror image of c in the printable range), so a lost,
repeated or damaged byte shows.
"""

import argparse
import sys
import time
from pathlib import Path

from PioFrame import DEFAULT_DATA_WORDS, STATUS_NAMES, buildDataFrame, frameToHex
from PioLink import Link, LinkError

CLOCK_HZ = 27_000_000
BAUD = 115200
RX_PAD, TX_PAD = 0, 1

# frame statuses worth resending: 1 bad checksum, 4 timeout (the frame was damaged on the serial link and had
# no effect), 6 TX FIFO too full (the engine is still working through the last frame)
RESEND_STATUSES = {1, 4, 6}
RESEND_ATTEMPTS = 8

PRINTABLE_FIRST, PRINTABLE_LAST = 0x20, 0x7E
PRINTABLE_COUNT = PRINTABLE_LAST - PRINTABLE_FIRST + 1
MIRROR_SUM = PRINTABLE_FIRST + PRINTABLE_LAST        # c + mirror(c)
FRAME_LENGTH = 4


class UartError(Exception):
    pass


def uartClkDiv(clockHz=CLOCK_HZ, baud=BAUD):
    """The state machine clock divider for 8 PIO cycles per bit (29.296875 at 27 MHz and 115200: exact in the 16.8 divider)."""
    return clockHz / (8 * baud)


def loadArgsRx(clkDiv=None):
    """PioLoad.py arguments for UartRx.pio: the RX pin (pad 0) is the IN pin and the JMP pin, shift right, an input."""
    div = uartClkDiv() if clkDiv is None else clkDiv
    return f"--clkDiv {div} --inBase {RX_PAD} --jmpPin {RX_PAD} --inShift right --pinsDirInit 0x0"


def loadArgsTx(clkDiv=None):
    """PioLoad.py arguments for UartTx.pio: the TX pin (pad 1) is the SET and OUT pin, driven high (idle) from the start."""
    div = uartClkDiv() if clkDiv is None else clkDiv
    bit = 1 << TX_PAD
    return (f"--clkDiv {div} --setBase {TX_PAD} --setCount 1 --outBase {TX_PAD} --outCount 1 --outShift right "
            f"--pinsOutInit {bit:#x} --pinsDirInit {bit:#x}")


def testFrame(round):
    """The 4 bytes of a test round (Board.rs testFrame)."""
    offset = round % PRINTABLE_COUNT
    return bytes([0x41, 0x55, PRINTABLE_FIRST + offset, PRINTABLE_LAST - offset])


def testBytes(firstRound, rounds):
    return b"".join(testFrame(firstRound + i) for i in range(rounds))


def nextCharacter(c):
    return PRINTABLE_FIRST if c == PRINTABLE_LAST else c + 1


def checkStream(data):
    """Checks a stream of test frames that may start anywhere: finds the first 'A', 'U' and then every whole frame must
    be 'A', 'U', c, 0x9E - c with c one above the c of the frame before. Returns (frames, problems)."""
    start = next((i for i in range(len(data) - 1) if data[i] == 0x41 and data[i + 1] == 0x55), None)
    if start is None:
        return 0, ["no frame start ('A', 'U') in the stream"]
    problems, frames, previous = [], 0, None
    for i in range(start, len(data) - FRAME_LENGTH + 1, FRAME_LENGTH):
        a, u, c, mirror = data[i:i + FRAME_LENGTH]
        if (a, u) != (0x41, 0x55) or not PRINTABLE_FIRST <= c <= PRINTABLE_LAST or c + mirror != MIRROR_SUM:
            problems.append(f"bad frame {data[i:i + FRAME_LENGTH].hex()} at byte {i}")
            previous = None
            continue
        if previous is not None and c != nextCharacter(previous):
            problems.append(f"frame at byte {i} has {c:02x} after {previous:02x}: a frame was lost or repeated")
        previous = c
        frames += 1
    return frames, problems


def receiveBytes(link, count, timeout=10.0, engine=0):
    """The next `count` bytes the loaded receiver got (RX words, the byte in bits 31:24)."""
    words = link.readWords(count, timeout, engine)
    return bytes((word >> 24) & 0xFF for word in words)


def sendBytes(link, data, timeout=5.0, engine=0, pace=0.0):
    """Sends bytes through the loaded transmitter, as TX words in frames of up to DEFAULT_DATA_WORDS. A byte takes 87 us on the
    wire and a frame about 3 ms to reach the FPGA at 115200 baud, so the transmitter always keeps up. `engine` is the one that has
    the transmitter; `pace` seconds between frames spread a long send out (so that something else can happen meanwhile)."""
    for start in range(0, len(data), DEFAULT_DATA_WORDS):
        frame = buildDataFrame(list(data[start:start + DEFAULT_DATA_WORDS]), engine)
        for attempt in range(RESEND_ATTEMPTS):
            link.send(frame)
            status = link.expectAck(timeout, engine)
            if status == 0:
                break
            if status not in RESEND_STATUSES or attempt == RESEND_ATTEMPTS - 1:
                raise LinkError(f"UART bytes refused: {STATUS_NAMES.get(status, status)}")
            time.sleep(0.01)
        if pace:
            time.sleep(pace)


# the bytes of the simulation script's transmit half (PioUartTb.cpp has the same list)
SIM_TX_BYTES = bytes([0x41, 0x55, 0x20, 0x7E, 0x00, 0xFF, 0x55, 0xAA])


def writeScript(prefix):
    """Writes the data frames of the simulation script: <prefix>tx.hex, the 8 bytes the transmitter has to send (engine 0), and
    <prefix>tx1.hex, the same for a transmitter on engine 1."""
    Path(prefix).parent.mkdir(parents=True, exist_ok=True)
    Path(f"{prefix}tx.hex").write_text(frameToHex(buildDataFrame(list(SIM_TX_BYTES))))
    Path(f"{prefix}tx1.hex").write_text(frameToHex(buildDataFrame(list(SIM_TX_BYTES), engine=1)))      # the same bytes for a transmitter on engine 1


def buildParser():
    parser = argparse.ArgumentParser(description="UART through the FPGA's loadable engine")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p):
        p.add_argument("--port", required=True, help="serial port, e.g. /dev/ttyUSB1")
        p.add_argument("--baud", type=int, default=115200)

    p = sub.add_parser("load", help="load the receiver or the transmitter")
    common(p)
    p.add_argument("which", choices=["rx", "tx"])
    p.add_argument("--engine", type=int, default=None, choices=[0, 1], help="engine to load (default: 0, so a receiver and a transmitter are the two halves)")
    p.add_argument("--clkDiv", type=float, default=None, help=f"clock divider (default {uartClkDiv()}: 115200 baud at 27 MHz)")
    p = sub.add_parser("receive", help="print the next bytes the receiver gets")
    common(p)
    p.add_argument("count", type=int)
    p.add_argument("--timeout", type=float, default=10.0)
    p.add_argument("--engine", type=int, default=0, choices=[0, 1], help="the engine that has the receiver")
    p = sub.add_parser("send", help="send bytes with the transmitter")
    common(p)
    p.add_argument("hexbytes")
    p.add_argument("--engine", type=int, default=0, choices=[0, 1], help="the engine that has the transmitter")
    p = sub.add_parser("script", help="write the simulation frame")
    p.add_argument("--dry-run", required=True, metavar="PREFIX")
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "script":
        writeScript(args.dry_run)
        print(f"wrote {args.dry_run}tx.hex and {args.dry_run}tx1.hex")
        return 0
    try:
        if args.command == "load":
            from PicoSupport import loadProgram
            loadArgs = loadArgsRx(args.clkDiv) if args.which == "rx" else loadArgsTx(args.clkDiv)
            engine = args.engine or 0
            loadProgram("UartRx.pio" if args.which == "rx" else "UartTx.pio", args.port, f"{loadArgs} --engine {engine}")
            print(f"loaded the UART {'receiver on pad 0' if args.which == 'rx' else 'transmitter on pad 1'}")
            return 0
        with Link.open(args.port, args.baud) as link:
            if args.command == "receive":
                print(receiveBytes(link, args.count, args.timeout, args.engine).hex())
            else:
                sendBytes(link, bytes.fromhex(args.hexbytes), engine=args.engine)
    except (LinkError, UartError, ValueError) as error:
        sys.exit(f"error: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
