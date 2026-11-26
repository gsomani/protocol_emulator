#!/usr/bin/env python3
"""Serial link tester for the PIO UART project (needs pyserial).

  SerialTest.py list
  SerialTest.py loop  --port /dev/ttyUSB1 [--pattern all|random|counter|aa55]
                      [--bytes 4096] [--block 64] [--gapMs 5]
  SerialTest.py serve --port /dev/ttyUSB0

loop   The laptop sends known bytes and checks that the same bytes come back.
       Use it against the FPGA echo (T1) and for block streaming (T6).
serve  The laptop echoes every byte it receives. Use it as the far end for the
       Pico's PIO UART through a 3.3 V USB-serial adapter (T4): the Pico sends
       frames and expects them back.
list   Show the serial ports pyserial can see.

Exit status: 0 pass, 1 test failed, 2 usage or port error.
Use `--port loop://` to self-test the script without any hardware.
"""

import argparse
import random
import sys
import threading
import time

try:
    import serial
    import serial.tools.list_ports
except ImportError:
    sys.exit("pyserial is required: pip install pyserial")

EXIT_PASS = 0
EXIT_FAIL = 1
EXIT_USAGE = 2


def openPort(portName, baud, timeoutS):
    """Opens the port as 8N1 without flow control, or exits with a hint."""
    try:
        return serial.serial_for_url(
            portName,
            baudrate=baud,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=timeoutS,
            xonxoff=False,
            rtscts=False,
            dsrdtr=False,
        )
    except PermissionError:
        sys.exit(
            f"permission denied on {portName}: add yourself to the serial group "
            "(Fedora: sudo usermod -aG dialout $USER, then log in again)"
        )
    except (serial.SerialException, OSError) as error:
        sys.exit(f"cannot open {portName}: {error}")


def makePattern(name, count, seed):
    """Returns `count` bytes of the named pattern."""
    if name == "all":
        return bytes(i % 256 for i in range(count))
    if name == "counter":
        return bytes((i * 7 + 3) % 256 for i in range(count))
    if name == "aa55":
        return bytes(0x55 if i % 2 else 0xAA for i in range(count))
    if name == "random":
        generator = random.Random(seed)
        return bytes(generator.randrange(256) for _ in range(count))
    raise ValueError(name)


LOOKAHEAD = 8     # bytes that must agree again for a repair to be accepted
MAX_SKIP = 16     # longest run of lost or extra bytes treated as one event


def alignStreams(sent, received):
    """Walks both streams and returns (events, lost, extra, corrupted).

    One dropped byte shifts everything after it, so a plain position-by-position
    compare would call the rest of the stream wrong. On a mismatch this tries, in
    order of size, a corrupted byte, then lost bytes, then extra bytes, and keeps
    the first repair after which the next LOOKAHEAD bytes agree again.
    """
    def agrees(i, j):
        n = min(LOOKAHEAD, len(sent) - i, len(received) - j)
        return n <= 0 or sent[i:i + n] == received[j:j + n]

    i = j = 0
    lost = extra = corrupted = 0
    events = []
    while i < len(sent) and j < len(received):
        if sent[i] == received[j]:
            i += 1
            j += 1
            continue
        repairs = [("corrupted", 1, 1)]
        for k in range(1, MAX_SKIP + 1):
            repairs += [("lost", k, 0), ("extra", 0, k)]
        for kind, di, dj in repairs:
            if agrees(i + di, j + dj):
                break
        else:  # nothing resynchronises: count one corrupted byte and move on
            kind, di, dj = "corrupted", 1, 1
        if kind == "corrupted":
            corrupted += 1
            events.append(f"  index {i}: sent {sent[i]:02x}, got {received[j]:02x}")
        elif kind == "lost":
            lost += di
            events.append(f"  index {i}: lost {di} byte(s) {sent[i:i + di].hex()}")
        else:
            extra += dj
            events.append(f"  index {i}: {dj} extra byte(s) {received[j:j + dj].hex()}")
        i += di
        j += dj
    if i < len(sent):
        lost += len(sent) - i
        events.append(f"  index {i}: lost the last {len(sent) - i} byte(s)")
    if j < len(received):
        extra += len(received) - j
        events.append(f"  after index {len(sent)}: {len(received) - j} extra byte(s)")
    return events, lost, extra, corrupted


def describeMismatch(sent, received):
    """Human-readable summary of how `received` differs from `sent`."""
    events, lost, extra, corrupted = alignStreams(sent, received)
    lines = [f"sent {len(sent)} byte(s), received {len(received)}",
             f"{lost} lost, {extra} extra, {corrupted} corrupted"]
    lines.extend(events[:8])
    if len(events) > 8:
        lines.append(f"  ... and {len(events) - 8} more difference(s)")
    return lines


def runLoop(args):
    """Host-initiated echo test; returns an exit status."""
    port = openPort(args.port, args.baud, 0.05)
    sent = makePattern(args.pattern, args.bytes, args.seed)
    received = bytearray()
    stop = threading.Event()

    def reader():
        while not stop.is_set():
            chunk = port.read(256)
            if chunk:
                received.extend(chunk)

    port.reset_input_buffer()
    readerThread = threading.Thread(target=reader, daemon=True)
    readerThread.start()

    start = time.monotonic()
    for offset in range(0, len(sent), args.block):
        port.write(sent[offset:offset + args.block])
        port.flush()
        if args.gapMs:
            # port.flush() returns once the USB transfer is done, not when the UART line has
            # finished, so wait out the block's own line time first; gapMs is then a real idle gap.
            lineTime = len(sent[offset:offset + args.block]) * 10 / args.baud
            time.sleep(lineTime + args.gapMs / 1000.0)

    # Wait for the echo, giving up when nothing new arrives for `timeout` seconds.
    lastCount, lastChange = -1, time.monotonic()
    while len(received) < len(sent) and time.monotonic() - lastChange < args.timeout:
        if len(received) != lastCount:
            lastCount, lastChange = len(received), time.monotonic()
        time.sleep(0.01)
    time.sleep(0.2)  # let stray extra bytes show up
    elapsed = time.monotonic() - start
    stop.set()
    readerThread.join(timeout=1)
    port.close()

    got = bytes(received)
    ok = got == sent
    rate = len(sent) / elapsed if elapsed > 0 else 0.0
    print(f"pattern={args.pattern} bytes={len(sent)} block={args.block} gapMs={args.gapMs} "
          f"baud={args.baud}: sent {len(sent)}, received {len(got)} in {elapsed:.2f}s ({rate:.0f} B/s)")
    if ok:
        print("PASS: every byte came back unchanged")
        return EXIT_PASS
    print("FAIL:")
    for line in describeMismatch(sent, got):
        print("  " + line)
    return EXIT_FAIL


def runServe(args):
    """Echoes everything received until Ctrl-C; returns an exit status."""
    port = openPort(args.port, args.baud, 0.1)
    total = 0
    lastReport = time.monotonic()
    print(f"echoing on {args.port} at {args.baud} 8N1 (Ctrl-C to stop)")
    try:
        while True:
            data = port.read(max(1, port.in_waiting))
            if data:
                port.write(data)
                total += len(data)
            if time.monotonic() - lastReport >= 1.0:
                lastReport = time.monotonic()
                print(f"echoed {total} byte(s)", flush=True)
    except KeyboardInterrupt:
        print(f"\nstopped: echoed {total} byte(s)")
    finally:
        port.close()
    return EXIT_PASS


def runList(_args):
    # Built-in ttyS* ports have no hardware id; they are noise on a laptop.
    ports = [p for p in serial.tools.list_ports.comports() if p.hwid != "n/a"]
    if not ports:
        print("no USB serial ports found (is the board plugged in? are you in the dialout group?)")
    for info in sorted(ports, key=lambda p: p.device):
        print(f"{info.device}\t{info.description}")
    return EXIT_PASS


def buildParser():
    parser = argparse.ArgumentParser(description="Serial link tester for the PIO UART project")
    sub = parser.add_subparsers(dest="command", required=True)

    def addPort(p):
        p.add_argument("--port", required=True, help="e.g. /dev/ttyUSB1, or loop:// for a self-test")
        p.add_argument("--baud", type=int, default=115200)

    loopParser = sub.add_parser("loop", help="send bytes, expect them echoed back")
    addPort(loopParser)
    loopParser.add_argument("--pattern", choices=["all", "random", "counter", "aa55"], default="all")
    loopParser.add_argument("--bytes", type=int, default=1024, help="total bytes to send")
    loopParser.add_argument("--block", type=int, default=64, help="bytes per write")
    loopParser.add_argument("--gapMs", type=float, default=5.0, help="idle time on the line between blocks (0 = back-to-back)")
    loopParser.add_argument("--timeout", type=float, default=2.0, help="seconds without new data before giving up")
    loopParser.add_argument("--seed", type=int, default=1, help="seed for the random pattern")
    loopParser.set_defaults(handler=runLoop)

    serveParser = sub.add_parser("serve", help="echo every received byte")
    addPort(serveParser)
    serveParser.set_defaults(handler=runServe)

    listParser = sub.add_parser("list", help="list serial ports")
    listParser.set_defaults(handler=runList)
    return parser


def main():
    args = buildParser().parse_args()
    if args.command == "loop" and (args.bytes < 1 or args.block < 1):
        sys.exit("--bytes and --block must be at least 1")
    return args.handler(args)


if __name__ == "__main__":
    sys.exit(main())
