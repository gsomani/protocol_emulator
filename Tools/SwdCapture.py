#!/usr/bin/env python3
"""Decodes the SWD capture the Pico's SwdCapture firmware prints (Pico/src/bin/SwdCapture.rs).

  SwdCapture.py --pico /dev/ttyACM0            wait for a capture and decode it
  SwdCapture.py --file capture.txt             decode saved text
  SwdCapture.py --csv logic2.csv               decode a logic analyser export (Saleae Logic 2 digital CSV)
  SwdCapture.py --vcd capture.vcd              decode a VCD file (sigrok-cli -d fx2lafw ... -O vcd)
  SwdCapture.py --pico /dev/ttyACM0 --raw      also print the raw bit stream

The firmware records SWDIO once per SWCLK cycle; this script rebuilds the SWD frames from those
bits: line resets, the JTAG-to-SWD select sequence, the request packets, the turnaround, the
3-bit acknowledge the target drove and the data with its parity. An acknowledge of 111 means the
target did not drive SWDIO at all (the pull-up held it high): the host's side is on the wire but
nothing answered.
"""

import argparse
import bisect
import csv
import re
import sys
import time
from dataclasses import dataclass
from pathlib import Path

from PicoSupport import openPicoPort
from PioSwd import JTAG_TO_SWD
ACK_NAMES = {(1, 0, 0): "OK", (0, 1, 0): "WAIT", (0, 0, 1): "FAULT",
             (1, 1, 1): "none (SWDIO stayed high: the target did not drive it)",
             (0, 0, 0): "none (SWDIO was held low)"}
DP_READ = {0x0: "DPIDR", 0x4: "CTRL/STAT", 0x8: "RESEND", 0xC: "RDBUFF"}
DP_WRITE = {0x0: "ABORT", 0x4: "CTRL/STAT", 0x8: "SELECT", 0xC: "TARGETSEL"}
LINE = re.compile(r"SwdCapture: data ((?:[0-9a-f]{8} ?)+)")


@dataclass
class Event:
    index: int
    text: str


def wordsFromText(text):
    """The sample words between 'begin' and 'end' of a capture in the firmware's text output."""
    words, capturing = [], False
    for line in text.splitlines():
        if "SwdCapture: begin" in line:
            words, capturing = [], True
        elif "SwdCapture: end" in line and capturing:
            return words
        elif capturing:
            found = LINE.search(line)
            if found:
                words += [int(w, 16) for w in found.group(1).split()]
    return words if capturing and words else None


def bitsFromWords(words):
    """The samples in time order: the first sample is the top bit of the first word."""
    return [(w >> (31 - i)) & 1 for w in words for i in range(32)]


def samplesFromTransitions(rows, clkColumn=0, dioColumn=1):
    """One SWDIO sample per SWCLK cycle from a logic analyser's transitions.

    rows: (time, [values of every channel]) at each change, in time order (a Saleae Logic 2 digital
    CSV export). A sample is SWDIO in the middle of each low phase of SWCLK, from a falling edge to
    the next rising edge: the host's bit has been put on the line by then and the target's has
    settled, the same point the Pico's SwdCapture firmware samples."""
    clk = [(t, v[clkColumn]) for t, v in rows]
    dioTimes = [t for t, _ in rows]
    dioValues = [v[dioColumn] for _, v in rows]
    bits = []
    for i in range(1, len(clk)):
        if clk[i - 1][1] == 1 and clk[i][1] == 0:                      # falling edge
            fall = clk[i][0]
            rise = next((t for t, v in clk[i + 1:] if v == 1), None)
            if rise is None:
                break
            middle = fall + (rise - fall) / 2
            index = bisect.bisect_right(dioTimes, middle) - 1
            bits.append(int(dioValues[max(index, 0)]))
    return bits


def scanChannels(rows):
    """Tries every (SWCLK, SWDIO) pair of channels and ranks them by how much SWD they decode.

    A pair is scored by line resets and request packets found (a request is worth more than a reset, an
    acknowledged one more still). Returns [(score, clk, dio, counts)] best first; channels that never
    change are skipped."""
    width = min((len(v) for _, v in rows), default=0)
    changes = [sum(1 for i in range(1, len(rows)) if rows[i][1][c] != rows[i - 1][1][c]) for c in range(width)]
    active = [c for c in range(width) if changes[c] >= 8]
    results = []
    for clk in active:
        if changes[clk] < 64:                       # SWCLK toggles a lot: a request alone has 16 edges
            continue
        for dio in active:
            if dio == clk:
                continue
            bits = samplesFromTransitions(rows, clk, dio)
            if len(bits) < 32:
                continue
            _, counts = decode(bits)
            score = 10 * counts["resets"] + 5 * counts["requests"] + 20 * counts["ok"] + 5 * counts["wait"] + 5 * counts["targetsel"]
            if score:
                results.append((score, clk, dio, counts))
    return sorted(results, key=lambda r: -r[0])


def rowsFromVcd(path):
    """(time in seconds, [channel values]) from a VCD file such as sigrok-cli's `-O vcd`, one entry per change.

    Channels are ordered as declared in the file (D0, D1, ...)."""
    units = {"fs": 1e-15, "ps": 1e-12, "ns": 1e-9, "us": 1e-6, "ms": 1e-3, "s": 1.0}
    ids, scale, rows, values, now = [], 1e-9, [], {}, 0.0
    with open(path) as handle:
        text = handle.read()
    timescale = re.search(r"\$timescale\s+(\d+)\s*(\w+)\s*\$end", text)
    if timescale:
        scale = int(timescale.group(1)) * units[timescale.group(2)]
    for found in re.finditer(r"\$var\s+wire\s+1\s+(\S+)\s+(\S+)\s+\$end", text):
        ids.append(found.group(1))
    body = text[text.index("$enddefinitions"):]
    for line in body.splitlines()[1:]:
        line = line.strip()
        if not line:
            continue
        if line.startswith("#"):
            fields = line.split()
            if values:                                   # close the previous time step
                rows.append((now, [values.get(i, 1) for i in ids]))
            now = int(fields[0][1:]) * scale
            for token in fields[1:]:
                if token[0] in "01":
                    values[token[1:]] = int(token[0])
            continue
        if line[0] in "01" and line[1:] in ids:
            values[line[1:]] = int(line[0])
    if values:
        rows.append((now, [values.get(i, 1) for i in ids]))
    return rows


def rowsFromCsv(path):
    """(time, [channel values]) from a Saleae-style CSV: a header, then a time and one 0/1 column per channel."""
    rows = []
    with open(path, newline="") as handle:
        for record in csv.reader(handle):
            try:
                rows.append((float(record[0]), [int(float(x)) for x in record[1:]]))
            except (ValueError, IndexError):
                continue                                                  # the header or a blank line
    return rows


def value(bits):
    """An LSB-first field as a number."""
    return sum(b << i for i, b in enumerate(bits))


def parityOk(data, parityBit):
    return (data.bit_count() & 1) == parityBit


def requestAt(bits, i):
    """The decoded request starting at bits[i], or None if the 8 bits are not a valid packet."""
    packet = bits[i:i + 8]
    if len(packet) < 8:
        return None
    start, ap, rnw, a2, a3, parity, stop, park = packet
    if start != 1 or stop != 0 or park != 1 or parity != (ap ^ rnw ^ a2 ^ a3):
        return None
    return {"byte": value(packet), "ap": ap, "read": rnw, "address": (a3 << 3) | (a2 << 2)}


def describeRequest(req):
    space = "AP" if req["ap"] else "DP"
    if req["ap"]:
        name = f"register {req['address']:x}"
    else:
        name = (DP_READ if req["read"] else DP_WRITE)[req["address"]]
    return f"request {req['byte']:02x}: {'read' if req['read'] else 'write'} {space} {req['address']:x} ({name})"


def decode(bits):
    """Rebuilds the SWD traffic from the samples: a list of Events, and a dict of counts."""
    events = []
    counts = {"requests": 0, "targetsel": 0, "ok": 0, "wait": 0, "fault": 0, "silent": 0, "other": 0, "resets": 0}
    n, i = len(bits), 0
    pattern = [(JTAG_TO_SWD >> k) & 1 for k in range(16)]
    while i < n:
        if bits[i] == 1:
            j = i
            while j < n and bits[j] == 1:
                j += 1
            if j - i >= 50 and j < n:
                counts["resets"] += 1
                events.append(Event(i, f"line reset: {j - i} clocks of SWDIO high"))
                z = j
                while z < n and bits[z] == 0:
                    z += 1
                if z > j:
                    events.append(Event(j, f"idle: {z - j} clocks low"))
                if bits[z:z + 15] == pattern[1:]:
                    events.append(Event(z - 1, "JTAG-to-SWD select sequence (0xE79E)"))
                    z += 15
                i = z
                continue
            req = requestAt(bits, i)
            if req is None:
                i = i + 1 if j - i < 50 else j      # not a request: move on one bit
                continue
            counts["requests"] += 1
            events.append(Event(i, describeRequest(req)))
            ackBits = tuple(bits[i + 9:i + 12])
            if len(ackBits) < 3:
                events.append(Event(i, "  (capture ends inside the acknowledge)"))
                break
            ackName = ACK_NAMES.get(ackBits, f"unknown {ackBits}")
            isTargetsel = (not req["ap"]) and (not req["read"]) and req["address"] == 0xC
            events.append(Event(i + 9, f"  turnaround {bits[i + 8]}, acknowledge bits {''.join(map(str, ackBits))}: {ackName}"))
            end = i + 13
            if isTargetsel:
                counts["targetsel"] += 1
                data = value(bits[i + 13:i + 45])
                events.append(Event(i + 13, f"  TARGETSEL data {data:08x}, parity bit {bits[i + 45] if i + 45 < n else '?'}"))
                end = i + 46
            elif ackBits == (1, 0, 0):
                counts["ok"] += 1
                if req["read"]:
                    data = value(bits[i + 12:i + 44])
                    if i + 44 < n:
                        events.append(Event(i + 12, f"  read data {data:08x}, parity {'ok' if parityOk(data, bits[i + 44]) else 'WRONG'}"))
                    end = i + 46
                else:
                    data = value(bits[i + 13:i + 45])
                    if i + 45 < n:
                        events.append(Event(i + 13, f"  write data {data:08x}, parity {'ok' if parityOk(data, bits[i + 45]) else 'WRONG'}"))
                    end = i + 46
            elif ackBits == (0, 1, 0):
                counts["wait"] += 1
            elif ackBits == (0, 0, 1):
                counts["fault"] += 1
            elif ackBits in ((1, 1, 1), (0, 0, 0)):
                counts["silent"] += 1
            else:
                counts["other"] += 1
            i = max(end, i + 1)
            continue
        i += 1
    return events, counts


def verdict(counts):
    if not counts["requests"]:
        return "no request packet was found in the capture (check SWCLK on GP16, or that the FPGA sent anything)"
    answered = counts["requests"] - counts["targetsel"]            # a TARGETSEL write has no acknowledge
    if answered and counts["silent"] == answered and not counts["ok"]:
        return ("every acknowledge read as 'the target did not drive SWDIO': the host's bits are on the wire, "
                "but nothing answered (check the connection to the target's SWDIO pin, its ID, or its debug state)")
    if counts["ok"]:
        return f"the target answered: {counts['ok']} OK acknowledge(s), {counts['wait']} WAIT, {counts['fault']} FAULT"
    return "see the acknowledges above"


def captureComplete(text):
    """True when the last capture that began in `text` has also ended."""
    begin = text.rfind("SwdCapture: begin")
    return begin >= 0 and text.find("SwdCapture: end", begin) >= 0


def readPico(portName, timeout):
    port = openPicoPort(portName)
    text, deadline = "", time.monotonic() + timeout
    try:
        while time.monotonic() < deadline:
            text += port.read(2048).decode(errors="replace")
            if captureComplete(text):
                return text
    finally:
        port.close()
    return text


def main():
    parser = argparse.ArgumentParser(description="Decode an SWD capture from the Pico")
    parser.add_argument("--pico", help="Pico USB serial port, e.g. /dev/ttyACM0")
    parser.add_argument("--file", help="decode saved capture text instead")
    parser.add_argument("--csv", help="decode a logic analyser's digital CSV export (time, channel columns)")
    parser.add_argument("--vcd", help="decode a VCD file (for example from sigrok-cli -O vcd)")
    parser.add_argument("--clk", type=int, default=None, help="CSV column of SWCLK among the channels (default: scan all pairs)")
    parser.add_argument("--dio", type=int, default=None, help="CSV column of SWDIO among the channels (default: scan all pairs)")
    parser.add_argument("--timeout", type=float, default=60.0, help="seconds to wait for a capture")
    parser.add_argument("--raw", action="store_true", help="also print the bit stream")
    parser.add_argument("--save", help="save the capture text to this file")
    args = parser.parse_args()
    if sum(bool(x) for x in (args.pico, args.file, args.csv, args.vcd)) != 1:
        sys.exit("give one of --pico, --file, --csv or --vcd")
    if args.csv or args.vcd:
        rows = rowsFromCsv(args.csv) if args.csv else rowsFromVcd(args.vcd)
        clk, dio = args.clk, args.dio
        if (clk is None) != (dio is None):
            sys.exit("give both --clk and --dio, or neither")
        if clk is None or dio is None:
            ranked = scanChannels(rows)
            width = min((len(v) for _, v in rows), default=0)
            print(f"scanned {width} channel(s), {len(rows)} transitions")
            for score, c, d, counts in ranked[:5]:
                print(f"  SWCLK = channel {c}, SWDIO = channel {d}: score {score} ({counts['resets']} resets, {counts['requests']} requests, {counts['ok']} OK)")
            if not ranked:
                sys.exit("no channel pair decodes as SWD (is the FPGA sending, and are the probes on the right pins?)")
            clk, dio = ranked[0][1], ranked[0][2]
            print(f"using SWCLK = channel {clk}, SWDIO = channel {dio}")
        bits = samplesFromTransitions(rows, clk, dio)
        if not bits:
            sys.exit("no SWCLK cycles found in the CSV (check --clk and --dio, and that SWCLK toggles)")
        print(f"{len(bits)} SWCLK cycles")
    else:
        text = Path(args.file).read_text() if args.file else readPico(args.pico, args.timeout)
        if args.save:
            Path(args.save).write_text(text)
        words = wordsFromText(text)
        if not words:
            sys.exit("no capture found" + (" (is SwdCapture running, and did the FPGA send anything?)" if args.pico else ""))
        bits = bitsFromWords(words)
        print(f"{len(bits)} samples ({len(words)} words)")
    if args.raw:
        print("".join(map(str, bits)))
    events, counts = decode(bits)
    for event in events:
        print(f"[{event.index:6d}] {event.text}")
    print(f"summary: {counts}")
    print(verdict(counts))
    return 0


if __name__ == "__main__":
    sys.exit(main())
