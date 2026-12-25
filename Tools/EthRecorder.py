#!/usr/bin/env python3
"""Records the Ethernet line and the RMII of the Dock's RTL8201F with EthRecorder (Fpga/Ethernet/EthRecorder.sv, in the
PioLoadTopRMII bitstream) and decodes the recordings: reference data for our own PHY.

  EthRecorder.py record --port /dev/ttyUSB1 [--trigger tx|rx|both] [--send 48656c6c6f] [--out rec.txt] [--vcd rec.vcd]
        loads EthRecRead.pio on engine 1 (in place of EthMacRX), arms the recorder and reads the recording back
        (--send: a frame through EthMacTX on engine 0, which must be loaded: PioEthernet.py load tx); saves the words
        (hex, one a line) and prints what is in them
  EthRecorder.py decode --file rec.txt [--vcd rec.vcd] [--check tx|rx]
        the frames in a saved recording, on the line (the taps) and on the RMII; --check: exit 1 unless that direction
        has a frame with a good FCS on both, the same one; --vcd: a waveform of the 10 signals (PulseView, GTKWave)
  EthRecorder.py script --dry-run Build/Frames/Rec_
        the frames of the simulation: Rec_tx.hex and Rec_rx.hex (the trigger word for engine 1)
  EthRecorder.py manifest --out Build/EthernetRecording/Manifest.txt Fpga/Ethernet/Recordings/*.txt
        for EthernetRecordingTb: a line per recording, its path, the pair its frame is on (tx or rx) and the frame
        (hex, from the RMII, with a good FCS)
  EthRecorder.py compare --file rec.txt --ours ours.txt
        our transmitter (EthernetTX, in EthernetRecordingTb) against the RTL8201F's in a recording of the same frame:
        the same bytes, the same polarity, the same bit timing (to a sample, after the clocks' offset) and a start of
        idle of 250-350 ns; exit 1 unless so

A recording is a stream of bytes (EthRecorder.sv): an 8-byte header (0x5245, the number of words N, the index of the
trigger's word, DEPTH_LOG2, flags), then N 16-bit words {sample[9:0], run[5:0]}: the sample held for `run` clocks of
120 MHz. The sample's bits, bit 0 first: RXD0, RXD1, CRS_DV, TXD0, TXD1, TX_EN, RX-, RX+, TX-, TX+ (the last four the
wires tapped under J9).
"""

import argparse
import subprocess
import sys
from pathlib import Path

from PioEthernet import SFD, fcsOk
from PioFrame import LINK_BAUD, buildDataFrame, frameToHex
from PioLink import Link, LinkError, sendWithResend

TOOLS = Path(__file__).resolve().parent
PROGRAM = TOOLS.parent / "Fpga" / "Ethernet" / "EthRecRead.pio"
READ_ENGINE = 1
# PioLoad.py arguments (the Makefile has the same string, EthRecorderTest.py checks that)
REC_READ_LOAD_ARGS = ("--engine 1 --clkDiv 1 --inBase 21 --jmpPin 30 --setBase 6 --setCount 1 --sideBase 5 "
                      "--outBase 5 --outCount 3 --inShift right --autoPush 32 --outShift right --pinsOutInit 0x0 "
                      "--pinsDirInit 0xE0")
TRIGGERS = {"tx": 4, "rx": 1, "both": 5}       # the word EthRecRead puts on pins 5-7: bit 2 TX_EN, bit 0 CRS_DV
MAGIC = 0x5245
HEADER_BYTES = 8
CLOCK_NS = 1000 / 120                        # a sample
BIT_CLOCKS = 12                              # a bit at 10 Mb/s
DIBIT_CLOCKS = 24                            # an RMII dibit at 10 Mb/s (10 REF_CLK cycles)
SIGNALS = ["RXD0", "RXD1", "CRS_DV", "TXD0", "TXD1", "TX_EN", "RXminus", "RXplus", "TXminus", "TXplus"]
BIT = {name: n for n, name in enumerate(SIGNALS)}


class RecordingError(Exception):
    pass


# ------------------------------------------------------------------ the stream
def parseStream(words32):
    """The header (a dict) and the 16-bit words of a recording given as the engine's 32-bit words."""
    data = b"".join(w.to_bytes(4, "little") for w in words32)
    if len(data) < HEADER_BYTES:
        raise RecordingError("shorter than its header")
    magic = int.from_bytes(data[0:2], "little")
    if magic != MAGIC:
        raise RecordingError(f"not a recording: starts with {magic:04x}, not {MAGIC:04x}")
    count = int.from_bytes(data[2:4], "little")
    header = {"words": count, "trigger": int.from_bytes(data[4:6], "little"), "depthLog2": data[6],
              "wrapped": bool(data[7] & 1), "firedTX": bool(data[7] & 2), "firedRX": bool(data[7] & 4)}
    body = data[HEADER_BYTES:HEADER_BYTES + 2 * count]
    if len(body) < 2 * count:
        raise RecordingError(f"cut short: {len(body) // 2} of {count} words")
    return header, [int.from_bytes(body[i:i + 2], "little") for i in range(0, len(body), 2)]


def streamWords32(count):
    """How many 32-bit words the stream of a recording of `count` words takes."""
    return (HEADER_BYTES + 2 * count + 3) // 4


def expand(words16, trigger):
    """The samples, one per clock, and the clock the trigger's word starts at."""
    samples, triggerClock = [], 0
    for n, word in enumerate(words16):
        if n == trigger:
            triggerClock = len(samples)
        samples.extend([word >> 6] * (word & 0x3F))
    return samples, triggerClock


def encode(samples):
    """The words a recorder writes for these samples (the run of the last one included): for the tests."""
    words, value, run = [], samples[0], 0
    for s in samples:
        if s != value or run == 63:
            words.append(value << 6 | run)
            value, run = s, 0
        run += 1
    words.append(value << 6 | run)
    return words


def streamOf(words16, trigger=0, depthLog2=15, flags=0):
    """A recording as the engine sends it (32-bit words): for the tests and the bench."""
    data = (MAGIC.to_bytes(2, "little") + len(words16).to_bytes(2, "little") + trigger.to_bytes(2, "little")
            + bytes([depthLog2, flags]) + b"".join(w.to_bytes(2, "little") for w in words16))
    data += bytes(-len(data) % 4)
    return [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]


# ------------------------------------------------------------------ decoding
def bitOf(samples, name):
    shift = BIT[name]
    return [s >> shift & 1 for s in samples]


def pairLine(plus, minus):
    """The pair as one bit, as PairInput makes it: plus high and minus low a 1, the opposite a 0, else held."""
    out, level = [], 0
    for p, m in zip(plus, minus):
        if p != m:
            level = p
        out.append(level)
    return out


PREAMBLE_BITS = 6                            # of the preamble (1010...) wanted before an SFD: not a pattern in data


def framesFromBits(bitRuns):
    """Frames (bytes after the SFD; a last partial byte dropped) from runs of bits: lists of (clock, bit). The SFD must
    follow some preamble, so the end of a frame caught at the start of a recording is not taken for one."""
    frames, sfd = [], [(SFD >> k) & 1 for k in range(8)]
    for run in bitRuns:
        bits = [b for _, b in run]
        for i in range(PREAMBLE_BITS, len(bits) - 7):
            if bits[i:i + 8] == sfd and bits[i - PREAMBLE_BITS:i] == [1, 0] * (PREAMBLE_BITS // 2):
                data = bits[i + 8:]
                frames.append((run[i][0], bytes(sum(data[j + k] << k for k in range(8))
                                                for j in range(0, len(data) - 7, 8))))
                break
    return frames


def manchesterBits(line):
    """Runs of bits on a Manchester line (a 1 goes low to high in the middle of its bit): every transition is found,
    one about BIT_CLOCKS after a mid-bit one is the next mid-bit one (one about half that is a bit boundary), and a run
    ends when none comes."""
    edges = [t for t in range(1, len(line)) if line[t] != line[t - 1]]
    runs, k = [], 0
    while k < len(edges):
        # lock: a transition is mid-bit when the next one is a whole bit later (or there is none)
        if k + 1 < len(edges) and edges[k + 1] - edges[k] <= BIT_CLOCKS * 3 // 4:
            k += 1
        run, t = [(edges[k], line[edges[k]])], edges[k]
        k += 1
        while k < len(edges):
            gap = edges[k] - t
            if gap < BIT_CLOCKS // 4:                       # a glitch right after: skip
                k += 1
            elif gap <= BIT_CLOCKS * 3 // 4:                # a bit boundary
                k += 1
            elif gap <= BIT_CLOCKS * 5 // 4:                # the next mid-bit
                t = edges[k]
                run.append((t, line[t]))
                k += 1
            else:
                break
        runs.append(run)
    return runs


def rmiiTXBits(samples):
    """Runs of bits from TX_EN and TXD: a dibit every DIBIT_CLOCKS from the rise of TX_EN, taken in its middle."""
    enable, d0, d1 = bitOf(samples, "TX_EN"), bitOf(samples, "TXD0"), bitOf(samples, "TXD1")
    runs, t = [], 1
    while t < len(samples):
        if enable[t] and not enable[t - 1]:
            run, s = [], t + DIBIT_CLOCKS // 2
            while s < len(samples) and enable[s]:
                run += [(s, d0[s]), (s, d1[s])]
                s += DIBIT_CLOCKS
            runs.append(run)
            t = s
        t += 1
    return runs


def rmiiRXBits(samples):
    """Runs of bits from CRS_DV and RXD, as RMIIRX takes them: the dibits on a grid set by every change of RXD, taken in
    their middle, while CRS_DV was high at that dibit or the one before (it toggles at the end of a frame)."""
    crs, d0, d1 = bitOf(samples, "CRS_DV"), bitOf(samples, "RXD0"), bitOf(samples, "RXD1")
    runs, run, phase, crsLast, carrier = [], [], 0, 0, False
    for t in range(1, len(samples)):
        phase = 0 if (d0[t], d1[t]) != (d0[t - 1], d1[t - 1]) else (phase + 1) % DIBIT_CLOCKS
        if phase == DIBIT_CLOCKS // 2:
            carrier = bool(crs[t]) or (crsLast and carrier)
            crsLast = crs[t]
            if carrier:
                run += [(t, d0[t]), (t, d1[t])]
            elif run:
                runs.append(run)
                run = []
    if run:
        runs.append(run)
    return runs


def decode(header, words16):
    """{channel: [(clock from the trigger, frame bytes)]} for line TX, line RX (each pair combined as PairInput does),
    each of the four wires alone, RMII TX and RMII RX."""
    samples, triggerClock = expand(words16, header["trigger"])
    lines = {"line TX": pairLine(bitOf(samples, "TXplus"), bitOf(samples, "TXminus")),
             "line RX": pairLine(bitOf(samples, "RXplus"), bitOf(samples, "RXminus"))}
    # each wire alone too, against the input threshold (a minus wire inverted): what one tap gives, when the other is
    # off its pin
    for pair in ("TX", "RX"):
        lines[f"{pair}+ alone"] = bitOf(samples, f"{pair}plus")
        lines[f"{pair}- alone"] = [1 - b for b in bitOf(samples, f"{pair}minus")]
    out = {name: framesFromBits(manchesterBits(line)) for name, line in lines.items()}
    out["RMII TX"] = framesFromBits(rmiiTXBits(samples))
    out["RMII RX"] = framesFromBits(rmiiRXBits(samples))
    return {name: [(t - triggerClock, data) for t, data in frames] for name, frames in out.items()}, len(samples)


def describe(header, words16):
    """Lines about a recording, and its decoded channels."""
    channels, clocks = decode(header, words16)
    text = [f"{header['words']} words, {clocks} clocks ({clocks * CLOCK_NS / 1000:.1f} us); trigger at word "
            f"{header['trigger']} ({'TX_EN' if header['firedTX'] else ''}{'CRS_DV' if header['firedRX'] else ''})"
            f"{', the RAM went round before it' if header['wrapped'] else ''}"]
    for name, frames in channels.items():
        for t, data in frames:
            text.append(f"{name}: at {t * CLOCK_NS / 1000:+.2f} us, {len(data)} bytes, FCS "
                        f"{'good' if fcsOk(data) else 'BAD'}: {data[:24].hex()}{'...' if len(data) > 24 else ''}")
        if not frames:
            text.append(f"{name}: no frame")
    return text, channels


def checkDirection(channels, direction):
    """Problems (strings) with the frame of one direction: on the line and the RMII, a good FCS, the same bytes."""
    line, rmii = channels[f"line {direction.upper()}"], channels[f"RMII {direction.upper()}"]
    if not line or not rmii:
        return [f"{direction}: a frame missing (line {len(line)}, RMII {len(rmii)})"]
    problems = []
    for name, data in (("line", line[0][1]), ("RMII", rmii[0][1])):
        if not fcsOk(data):
            problems.append(f"{direction}: the {name} frame's FCS is bad")
    if line[0][1] != rmii[0][1]:
        problems.append(f"{direction}: line and RMII differ: {line[0][1].hex()} / {rmii[0][1].hex()}")
    return problems


def writeVcd(path, words16):
    """A waveform of the recording, a sample every 8.333 ns."""
    lines = ["$timescale 1 ps $end", "$scope module recorder $end"]
    lines += [f"$var wire 1 {chr(33 + n)} {name} $end" for n, name in enumerate(SIGNALS)]
    lines += ["$upscope $end", "$enddefinitions $end"]
    clock, last = 0, None
    for word in words16:
        value = word >> 6
        if value != last:
            changes = [f"{value >> n & 1}{chr(33 + n)}" for n in range(len(SIGNALS))
                       if last is None or (value ^ last) >> n & 1]
            lines.append(f"#{round(clock * CLOCK_NS * 1000)}")
            lines += changes
            last = value
        clock += word & 0x3F
    lines.append(f"#{round(clock * CLOCK_NS * 1000)}")
    Path(path).write_text("\n".join(lines) + "\n")


# ------------------------------------------------------------------ the board
def loadReader(port, baud):
    command = [sys.executable, str(TOOLS / "PioLoad.py"), str(PROGRAM), "--port", port, "--baud", str(baud)] + REC_READ_LOAD_ARGS.split()
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        sys.exit(f"loading {PROGRAM.name} failed: {result.stderr.strip() or result.stdout.strip()}")


def triggerFrame(trigger):
    return buildDataFrame([TRIGGERS[trigger]], READ_ENGINE)


def record(link, trigger, timeout, sendPayload=None):
    """Arms the recorder (EthRecRead must be running on engine 1), sends a frame if asked, and returns the recording
    as 32-bit words."""
    sendWithResend(link, triggerFrame(trigger), "the trigger word", 2.0, READ_ENGINE)
    if sendPayload is not None:
        from PioEthernet import EthernetError, ethernetFrame, sendFrame     # pylint: disable=import-outside-toplevel
        try:
            sendFrame(link, ethernetFrame(sendPayload))
        except EthernetError as error:
            raise RecordingError(str(error)) from error
    first = link.readWords(2, timeout, READ_ENGINE)
    count = int.from_bytes(b"".join(w.to_bytes(4, "little") for w in first)[2:4], "little")
    return first + link.readWords(streamWords32(count) - 2, 10.0, READ_ENGINE)


def readFile(path):
    return [int(line, 16) for line in Path(path).read_text().split()]


def report(words32, vcd=None, check=None):
    header, words16 = parseStream(words32)
    text, channels = describe(header, words16)
    print("\n".join(text))
    if vcd:
        writeVcd(vcd, words16)
        print(f"waveform: {vcd}")
    if check:
        problems = checkDirection(channels, check)
        for problem in problems:
            print(f"FAIL {problem}")
        if problems:
            return 1
        print(f"PASS: the {check} frame on the line and on the RMII, the same, FCS good")
    return 0


# ------------------------------------------------------------------ our PHY against the recordings
def manifestLine(path):
    """`path pair frame-hex` for a recording with one frame on one pair: the RMII's frame (with a good FCS)."""
    header, words16 = parseStream(readFile(path))
    channels, _ = decode(header, words16)
    for pair in ("tx", "rx"):
        good = [data for _, data in channels[f"RMII {pair.upper()}"] if fcsOk(data)]
        if good:
            if len(good) != 1:
                raise RecordingError(f"{path}: {len(good)} frames on the RMII {pair.upper()}, the bench wants one")
            return f"{path} {pair} {good[0].hex()}"
    raise RecordingError(f"{path}: no frame with a good FCS on the RMII")


START_OF_IDLE_NS = (250, 350)                # IEEE 802.3 clause 14.3.1.2.1
EDGE_TOLERANCE = 2                           # samples a mid-bit edge may be off the straight line through both
MAX_CLOCK_OFFSET = 1000e-6                   # the fit's slope (two crystals; a short frame fits loosely)


def transmitTiming(samples):
    """Of the TX pair in a recording: the run of bits with the frame, its mid-bit edges from the SFD on, the bits before
    the SFD, the bytes, and the start of idle (from the last mid-bit edge until the pair leaves TX+ high, TX- low)."""
    plus, minus = bitOf(samples, "TXplus"), bitOf(samples, "TXminus")
    sfd = [(SFD >> k) & 1 for k in range(8)]
    for run in manchesterBits(pairLine(plus, minus)):
        bits = [b for _, b in run]
        for i in range(PREAMBLE_BITS, len(bits) - 7):
            if bits[i:i + 8] == sfd and bits[i - PREAMBLE_BITS:i] == [1, 0] * (PREAMBLE_BITS // 2):
                data = bits[i + 8:]
                frame = bytes(sum(data[j + k] << k for k in range(8)) for j in range(0, len(data) - 7, 8))
                last = run[-1][0]
                end = next((t for t in range(last, len(samples)) if (plus[t], minus[t]) != (1, 0)), len(samples))
                return {"edges": [t for t, _ in run[i:]], "preamble": i, "frame": frame,
                        "idleNs": (end - last) * CLOCK_NS}
    return None


def compareTransmit(recording, ours):
    """Problems (strings) and notes of our transmitter's recording against the RTL8201F's, both as (header, words16)."""
    timing, notes, problems = {}, [], []
    for name, (header, words16) in (("recording", recording), ("ours", ours)):
        samples, _ = expand(words16, header["trigger"])
        timing[name] = transmitTiming(samples)
        if timing[name] is None:
            return [f"{name}: no frame on the TX pair"], notes
        # the polarity: TX+ alone must give the frame as it is (a 1 rises in the middle on TX+)
        alone = [d for _, d in framesFromBits(manchesterBits(bitOf(samples, "TXplus")))]
        if timing[name]["frame"] not in alone:
            problems.append(f"{name}: TX+ alone does not give the frame (polarity)")
    rec, our = timing["recording"], timing["ours"]
    if not fcsOk(rec["frame"]) or rec["frame"] != our["frame"]:
        problems.append(f"the frames differ or the FCS is bad: {rec['frame'][:16].hex()}... / {our['frame'][:16].hex()}...")
    notes.append(f"{len(our['frame'])} bytes, the same; preamble bits seen before the SFD: recording "
                 f"{rec['preamble']}, ours {our['preamble']}")
    # the mid-bit edges from the SFD on, one for one, on a straight line (the two clocks differ by some ppm)
    n = min(len(rec["edges"]), len(our["edges"]))
    if len(rec["edges"]) != len(our["edges"]):
        problems.append(f"mid-bit edges from the SFD on: recording {len(rec['edges'])}, ours {len(our['edges'])}")
    # ours comes from the clock it is compared on: every mid-bit edge exactly a bit after the one before
    offGrid = sum(1 for a, b in zip(our["edges"], our["edges"][1:]) if b - a != BIT_CLOCKS)
    if offGrid:
        problems.append(f"ours: {offGrid} mid-bit edge(s) not {BIT_CLOCKS} clocks after the one before")
    xs, ys = our["edges"][:n], rec["edges"][:n]
    mx, my = sum(xs) / n, sum(ys) / n
    slope = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sum((x - mx) ** 2 for x in xs)
    worst = max(abs(y - (my + slope * (x - mx))) for x, y in zip(xs, ys))
    notes.append(f"{n} mid-bit edges: the recording's clock {(slope - 1) * 1e6:+.1f} ppm against ours, every edge "
                 f"within {worst:.2f} samples ({worst * CLOCK_NS:.1f} ns) of that line")
    if abs(slope - 1) > MAX_CLOCK_OFFSET:
        problems.append(f"the clocks differ by {(slope - 1) * 1e6:+.0f} ppm (at most {MAX_CLOCK_OFFSET * 1e6:.0f})")
    if worst > EDGE_TOLERANCE:
        problems.append(f"a mid-bit edge {worst:.2f} samples off (at most {EDGE_TOLERANCE})")
    notes.append(f"start of idle: recording {rec['idleNs']:.0f} ns, ours {our['idleNs']:.0f} ns")
    low, high = START_OF_IDLE_NS
    if not low <= our["idleNs"] <= high:
        problems.append(f"our start of idle is {our['idleNs']:.0f} ns, not {low}-{high}")
    return problems, notes


def buildParser():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("record", help="arm the recorder, read the recording back, save and decode it")
    p.add_argument("--port", required=True)
    p.add_argument("--baud", type=int, default=LINK_BAUD)
    p.add_argument("--trigger", choices=sorted(TRIGGERS), default="both", help="a rise of TX_EN, of CRS_DV, or either")
    p.add_argument("--send", metavar="PAYLOAD", help="send a frame with this payload (hex) once armed")
    p.add_argument("--out", default="Build/Recording.txt", help="where to save the words (hex, one a line)")
    p.add_argument("--vcd", help="also write a waveform")
    p.add_argument("--timeout", type=float, default=60.0, help="seconds to wait for the trigger")
    p.add_argument("--no-load", action="store_true", help="EthRecRead is already running on engine 1")
    p = sub.add_parser("decode", help="the frames in a saved recording")
    p.add_argument("--file", required=True)
    p.add_argument("--vcd")
    p.add_argument("--check", choices=["tx", "rx"])
    p = sub.add_parser("script", help="write the simulation frames")
    p.add_argument("--dry-run", required=True, metavar="PREFIX")
    p = sub.add_parser("manifest", help="the recordings and their frames, for EthernetRecordingTb")
    p.add_argument("--out", required=True)
    p.add_argument("files", nargs="+")
    p = sub.add_parser("compare", help="our transmitter against a recording of the same frame")
    p.add_argument("--file", required=True, help="the recording (the RTL8201F)")
    p.add_argument("--ours", required=True, help="our transmitter's output, from EthernetRecordingTb")
    return parser


def main():
    args = buildParser().parse_args()
    try:
        if args.command == "script":
            for name in ("tx", "rx"):
                Path(f"{args.dry_run}{name}.hex").parent.mkdir(parents=True, exist_ok=True)
                Path(f"{args.dry_run}{name}.hex").write_text(frameToHex(triggerFrame(name)))
            print(f"wrote {args.dry_run}tx.hex and {args.dry_run}rx.hex")
            return 0
        if args.command == "decode":
            return report(readFile(args.file), args.vcd, args.check)
        if args.command == "manifest":
            lines = [manifestLine(path) for path in args.files]
            Path(args.out).parent.mkdir(parents=True, exist_ok=True)
            Path(args.out).write_text("\n".join(lines) + "\n")
            print(f"wrote {args.out}: {len(lines)} recording(s)")
            return 0
        if args.command == "compare":
            problems, notes = compareTransmit(parseStream(readFile(args.file)), parseStream(readFile(args.ours)))
            for line in notes:
                print(f"{Path(args.file).stem}: {line}")
            for problem in problems:
                print(f"FAIL {Path(args.file).stem}: {problem}")
            if problems:
                return 1
            print(f"PASS: {Path(args.file).stem}: our transmitter sends the frame as the RTL8201F did")
            return 0
        if not args.no_load:
            loadReader(args.port, args.baud)
        with Link.open(args.port, args.baud) as link:
            payload = bytes.fromhex(args.send) if args.send is not None else None
            print(f"armed (trigger {args.trigger}); waiting up to {args.timeout:.0f} s")
            words = record(link, args.trigger, args.timeout, payload)
        Path(args.out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.out).write_text("".join(f"{w:08x}\n" for w in words))
        print(f"saved {len(words)} words to {args.out}")
        return report(words, args.vcd)
    except (LinkError, RecordingError, OSError, ValueError) as error:
        sys.exit(f"error: {error}")


if __name__ == "__main__":
    sys.exit(main())
