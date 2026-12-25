#!/usr/bin/env python3
"""Generates the timing diagrams of the documentation website from the simulation.

  python3 Tools/PioTimingFigures.py [figure ...]     writes docs/Site/Figures/<Name>.html and Facts.json
  python3 Tools/PioTimingFigures.py --check          regenerates in memory and fails if a committed figure is stale

The diagrams are not drawn by hand. The script runs the existing testbenches (compiled with
Verilator, tracing on) with a waveform dump, reads the real signals of the engine, and turns them into SVG, so a diagram
shows what the RTL actually does. The text of each instruction comes from the `.pio` source.
Every number in a caption is measured from the trace too (bit lengths, sample positions, tick gaps,
byte values, stall length), and the figure stops with an error when a measurement contradicts what the
drawing assumes. The measured facts are also written to Facts.json; a page can use one as {{name}}
(BuildSite.py substitutes it). The result is committed, so building the site needs neither the simulator
nor this script, and --check shows when the committed figures no longer match the RTL.

Needs the assembled programs (Build/*.hex, *.json) and Build/Frames; `make timingFigures` builds them.
A page includes a figure with  <include src="Figures/UartTxTiming.html"></include>.
"""

import bisect
import json
import re
import statistics
import subprocess
import sys
from pathlib import Path

from PioFrame import CLOCK_HZ, HEADER_BYTES, PROG_ADDR_BITS, RESP_ACK, RESP_DATA, TYPE_DATA, TYPE_LOAD
from PioUsb import BIT_CYCLES as USB_BIT, J, K, SE0, SE1       # USB_BIT: PIO cycles per low-speed bit (20, at the core's 30 MHz)

root = Path(__file__).resolve().parent.parent
buildDir = root / "Build"
outDir = root / "docs" / "Site" / "Figures"
workDir = buildDir / "Timing"
oss = Path.home() / "oss-cad-suite" / "environment"

# ------------------------------------------------------------------------- simulation


# the flags of the simulations in the Makefile (vlSimFlags), plus the tracing
vlFlags = ["--timing", "--timescale", "1ns/1ps", "-j", "0", "-fno-gate", "-Wno-fatal", "-Wno-lint", "-Wno-style",
           "-Wno-TIMESCALEMOD", "-Wno-ZERODLY", "-IFpga/Sim"]
interfaces = sorted((root / "src" / "Interfaces").glob("*.sv"))
sim = root / "Fpga" / "Sim"
pio = root / "src" / "Pio"


def run(args):
    result = subprocess.run([str(a) for a in args], cwd=root, capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"command failed: {' '.join(str(a) for a in args)}\n{result.stdout}{result.stderr}")
    return result.stdout


def simulate(name, top, sources, scopes, cpp, window=None, params=()):
    """Build the C++ testbench `cpp` with its SystemVerilog top level `top` (Verilator, tracing on, `params` are its
    -G settings, those of the testbench in the Makefile), run it
    from the repository root (the testbenches read Build/Frames) and read its waveform, keeping only the
    signals in `scopes`. `window` = (start, length) in nanoseconds records just that part of the run
    (the testbench's ClockBench does that, see Fpga/Sim/ClockBench.h)."""
    workDir.mkdir(parents=True, exist_ok=True)
    mdir = workDir / Path(cpp).stem
    flags = ["--cc", "--exe", "--build", "--trace", *vlFlags, *params]
    files = [*interfaces, cpp, *sources]
    run(["verilator", *flags, "--top-module", top, "-o", "Vrun", "-Mdir", mdir, *files])
    vcd = workDir / f"{name}.vcd"
    args = [mdir / "Vrun", f"+trace={vcd}"]
    if window:
        args += [f"+dumpStartNs={window[0]}", f"+dumpLenNs={window[1]}"]
    run(args)
    waves = Waves(vcd, scopes)
    vcd.unlink()                      # a trace of a whole run is hundreds of megabytes
    return waves


# ------------------------------------------------------------------------- waveform reader


class Waves:
    """The value changes of a VCD, looked up by hierarchical name."""

    def __init__(self, path, scopes=None):
        """`scopes`: list of (scope or signal, depth) to keep, like $dumpvars(depth, scope): depth 0 is
        the scope and everything below it, depth 1 only the signals of the scope itself. None keeps everything."""
        self.names = {}        # full name -> (id, width)
        self.changes = {}      # id -> ([times], [values])
        scope = []
        ids = {}

        def wanted(full):
            if scopes is None:
                return True
            for name, depth in scopes:
                if full == name:                 # the name of a signal, not of a scope
                    return True
                if full.startswith(name + "."):
                    below = full[len(name) + 1:]
                    if depth == 0 or below.count(".") < depth:
                        return True
            return False

        with open(path) as f:
            for line in f:
                line = line.strip()          # Verilator indents the header
                if line.startswith("$scope"):
                    scope.append(line.split()[2])
                elif line.startswith("$upscope"):
                    scope.pop()
                elif line.startswith("$var"):
                    parts = line.split()
                    full = ".".join([n for n in scope if n != "TOP"] + [parts[4]])     # Verilator names the root TOP
                    if wanted(full):
                        self.names[full] = (parts[3], int(parts[2]))
                        ids[parts[3]] = ([], [])
                elif line.startswith("$enddefinitions"):
                    break
            time = 0
            for line in f:
                line = line.strip()
                if not line:
                    continue
                if line[0] == "#":
                    time = int(line[1:])
                elif line[0] == "b":
                    value, ident = line[1:].split()
                    if ident in ids:
                        ids[ident][0].append(time)
                        ids[ident][1].append(value)
                elif line[0] in "01xzXZ":
                    if line[1:] in ids:
                        ids[line[1:]][0].append(time)
                        ids[line[1:]][1].append(line[0])
        self.changes = ids

    def find(self, scope, name):
        full = f"{scope}.{name}"
        if full not in self.names:
            sys.exit(f"signal not found: {full}")
        return self.names[full][0]

    def at(self, ident, time):
        """Value (a string) just before `time` picoseconds."""
        times, values = self.changes[ident]
        i = bisect.bisect_left(times, time) - 1
        return values[i] if i >= 0 else "x"

    def edges(self, ident, value="1"):
        times, values = self.changes[ident]
        return [t for t, v in zip(times, values) if v == value]


def bits(value, high, low):
    """Bit field [high:low] of a binary string (as VCD writes it) as an integer; x gives -1."""
    width = len(value)
    field = value[width - 1 - high: width - low] if width > high else value[:width - low]
    return -1 if "x" in field.lower() else int(field, 2)


# state vector of one engine: src/Interfaces/PioStatePkg.sv, most significant field first
stateFields = [("pc", PROG_ADDR_BITS), ("x", 32), ("y", 32), ("osr", 32), ("isr", 32), ("osrCount", 6), ("isrCount", 6),
               ("delayCnt", 5), ("execValid", 1), ("execInstr", 16), ("irqWaitActive", 1), ("crc", 32), ("crcOn", 1)]


def unpack(value, width=None):
    width = width or sum(size for _, size in stateFields)
    value = value.rjust(width, "0")
    out, pos = {}, 0
    for name, size in stateFields:
        out[name] = int(value[pos:pos + size], 2) if "x" not in value[pos:pos + size] else -1
        pos += size
    return out


# ------------------------------------------------------------------------- program text


def programLines(name):
    """The instruction lines of a .pio file, in address order, without comments and labels."""
    text = (root / "Pico" / "src" / "PioPrograms" / f"{name}.pio").read_text()
    out = []
    for raw in text.split("\n"):
        line = raw.split(";")[0].strip()
        if not line or line.startswith("."):
            continue
        line = re.sub(r"^(public\s+)?\w+:\s*", "", line)
        if line:
            out.append(re.sub(r"\s+", " ", line))
    return out


# ------------------------------------------------------------------------- engine cycles


class Engine:
    """The cycles of one engine instance: every clock, or only the ticks."""

    def __init__(self, waves, scope, clkScope, extra=None):
        self.waves, self.scope = waves, scope
        sig = lambda n, s=scope: waves.find(s, n)
        self.ids = {"clk": waves.find(clkScope, "clk"), "tick": sig("tick"), "st": sig("st"), "nst": sig("nst"),
                    "stall": waves.find(scope + ".execute", "stall"), "instr": sig("instr"),
                    "txEmpty": sig("txEmpty"), "txPop": sig("txPop"), "rxPush": sig("rxPush"), "rxPushData": sig("rxPushData"),
                    "pinsSync": sig("pinsSync")}
        for key, (s, n) in (extra or {}).items():
            self.ids[key] = waves.find(s, n)
        clk = waves.edges(self.ids["clk"], "1")
        self.edgesPs = clk
        self.periodPs = statistics.median(b - a for a, b in zip(clk[:200], clk[1:200]))

    def cycles(self, start, stop, ticksOnly):
        """Samples between two times, each a dict of the signals just before the clock edge."""
        out = []
        for t in self.edgesPs:
            if t < start or t > stop:
                continue
            w, i = self.waves, self.ids
            if ticksOnly and w.at(i["tick"], t) != "1":
                continue
            sample = {"t": t, "tick": w.at(i["tick"], t) == "1", "stall": w.at(i["stall"], t) == "1",
                      "txEmpty": w.at(i["txEmpty"], t) == "1", "txPop": w.at(i["txPop"], t) == "1",
                      "rxPush": w.at(i["rxPush"], t) == "1", "instr": int(w.at(i["instr"], t), 2),
                      "pinsSync": w.at(i["pinsSync"], t)}
            st, nst = unpack(w.at(i["st"], t)), unpack(w.at(i["nst"], t))
            sample["st"], sample["nst"] = st, nst
            for key in i:
                if key not in sample and key not in ("clk", "st", "nst"):
                    sample[key] = w.at(i[key], t)
            out.append(sample)
        return out


def segments(cycles, text):
    """Instruction segments: (first sample, samples long, pc, stalled), measured in samples.

    An instruction issues on a tick with no delay left and then lasts 1 + delay ticks.
    Samples are either all clocks or only ticks; either way a segment runs until the next one."""
    issues = []
    for k, c in enumerate(cycles):
        if c["tick"] and c["st"]["delayCnt"] == 0:
            issues.append((k, c["st"]["pc"], c["stall"], c["st"]["execValid"], c["st"]["execInstr"]))
    out = []
    for n, (k, pc, stall, execValid, execInstr) in enumerate(issues):
        end = issues[n + 1][0] if n + 1 < len(issues) else len(cycles)
        label = text[pc] if pc < len(text) else "?"
        if execValid:
            label = f"exec {execInstr:04X}"
        out.append((k, end - k, pc, stall, label))
    return out


# ------------------------------------------------------------------------- SVG output


def esc(text):
    return str(text).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


class Diagram:
    """A timing diagram: lanes stacked under a ruler, one column per sample."""

    labelWidth = 128
    laneGap = 10

    def __init__(self, samples, cellWidth=None, unit="PIO cycle", rulerEvery=8, rulerOrigin=0, labelEvery=1):
        # without a cell width the diagram is about 1000 units wide, which is close to the page width
        cellWidth = cellWidth or (1000 - self.labelWidth - 12) / samples
        self.n, self.cw, self.unit = samples, cellWidth, unit
        self.rulerEvery, self.rulerOrigin, self.labelEvery = rulerEvery, rulerOrigin, labelEvery
        self.y = 30
        self.parts = []
        self.grid = []

    def x(self, k):
        return self.labelWidth + k * self.cw

    def lane(self, name, height):
        top = self.y
        self.parts.append(f'<text class="dText" x="6" y="{top + height / 2 + 4:g}">{esc(name)}</text>')
        self.y += height + self.laneGap
        return top

    def segments(self, name, segs):
        top = self.lane(name, 30)
        for first, length, _pc, stall, label in segs:
            w = length * self.cw
            cls = "dSeg stall" if stall else "dSeg"
            self.parts.append(f'<rect class="{cls}" x="{self.x(first) + 0.5:g}" y="{top}" width="{w - 1:g}" height="30" rx="4"/>')
            shown = label + (" (stall)" if stall else "")
            word = label.split(" ")[0]
            if len(shown) * 6.2 <= w - 6:
                self.parts.append(f'<text class="dSub dMid" x="{self.x(first) + w / 2:g}" y="{top + 19}">{esc(shown)}</text>')
            elif len(word) * 6.2 <= w - 6:
                self.parts.append(f'<text class="dSub dMid" x="{self.x(first) + w / 2:g}" y="{top + 19}">{esc(word)}</text>')
            elif len(word) * 6.0 <= 28:
                cx = self.x(first) + w / 2 + 4
                self.parts.append(f'<text class="dSub dMid" transform="rotate(-90 {cx:g} {top + 15})" x="{cx:g}" y="{top + 15}">{esc(word)}</text>')

    def wave(self, name, values, lowLabel="", highLabel=""):
        top = self.lane(name, 26)
        hi, lo = top + 3, top + 23
        d, prev = "", None
        for k, v in enumerate(values):
            y = hi if v else lo
            if prev is None:
                d += f"M{self.x(k):g} {y}"
            elif v != prev:
                d += f" L{self.x(k):g} {y}"
            d += f" L{self.x(k + 1):g} {y}"
            prev = v
        self.parts.append(f'<path class="dLine wave" d="{d}"/>')

    def bus(self, name, values, fmt=str):
        top = self.lane(name, 24)
        k = 0
        while k < len(values):
            j = k
            while j + 1 < len(values) and values[j + 1] == values[k]:
                j += 1
            x0, x1 = self.x(k), self.x(j + 1)
            self.parts.append(f'<rect class="dBus" x="{x0 + 0.5:g}" y="{top}" width="{x1 - x0 - 1:g}" height="24" rx="3"/>')
            shown = fmt(values[k])
            if len(shown) * 6.2 <= x1 - x0 - 4:
                self.parts.append(f'<text class="dSub dMid" x="{(x0 + x1) / 2:g}" y="{top + 16}">{esc(shown)}</text>')
            k = j + 1

    def marks(self, name, indices, label=""):
        top = self.lane(name, 22)
        for k in indices:
            cx = self.x(k) + self.cw / 2
            self.parts.append(f'<path class="dMark" d="M{cx - 5:g} {top + 20} L{cx + 5:g} {top + 20} L{cx:g} {top + 6} Z"/>')
            if label:
                self.parts.append(f'<text class="dSub dMid" x="{cx:g}" y="{top + 4}">{esc(label)}</text>')

    def spans(self, name, items):
        """Brackets under the diagram: items are (first sample, last sample + 1, text)."""
        top = self.lane(name, 30)
        for a, b, text in items:
            x0, x1 = self.x(a) + 1, self.x(b) - 1
            self.parts.append(f'<path class="dLine span" d="M{x0:g} {top + 4} L{x0:g} {top + 10} L{x1:g} {top + 10} L{x1:g} {top + 4}"/>')
            self.parts.append(f'<text class="dLabel dMid" x="{(x0 + x1) / 2:g}" y="{top + 26}">{esc(text)}</text>')

    def vlines(self, indices):
        self.grid += indices

    def svg(self, label):
        width = self.labelWidth + self.n * self.cw + 12
        height = self.y + 6
        head = []
        for k in range(self.n + 1):
            if (k - self.rulerOrigin) % self.rulerEvery == 0:
                head.append(f'<line class="dGrid" x1="{self.x(k):g}" y1="22" x2="{self.x(k):g}" y2="{height - 6}"/>')
                if k < self.n and ((k - self.rulerOrigin) // self.rulerEvery) % self.labelEvery == 0:
                    head.append(f'<text class="dSub" x="{self.x(k) + 2:g}" y="14">{k - self.rulerOrigin}</text>')
        for k in self.grid:
            head.append(f'<line class="dCut" x1="{self.x(k):g}" y1="22" x2="{self.x(k):g}" y2="{height - 6}"/>')
        head.append(f'<text class="dSub" x="6" y="14">{esc(self.unit)} number</text>')
        return (f'<svg viewBox="0 0 {width:g} {height:g}" style="max-width:{width:g}px" role="img" aria-label="{esc(label)}">\n'
                + "\n".join(head + self.parts) + "\n</svg>")


def figure(diagram, label, caption):
    return f'<figure class="diagram timing">\n{diagram.svg(label)}\n<figcaption>{caption}</figcaption>\n</figure>\n'


facts = {}               # measured numbers, written to Facts.json
stale = []               # figures whose committed text differs from what the trace gives (--check)
checkOnly = False


def fact(key, value):
    facts[key] = value
    return value


def writeFigure(name, html):
    path = outDir / f"{name}.html"
    if checkOnly:
        if not path.is_file() or path.read_text() != html:
            stale.append(name)
        return
    outDir.mkdir(parents=True, exist_ok=True)
    path.write_text(html)
    print(f"wrote docs/Site/Figures/{name}.html")


def plural(n, word):
    return f"{n} {word}" + ("" if n == 1 else "s")


def hexByte(bitList):
    """A byte from its bits, least significant first."""
    return sum(b << i for i, b in enumerate(bitList))


def clocksPerCycle(eng, cycles):
    gaps = [(b["t"] - a["t"]) / eng.periodPs for a, b in zip(cycles, cycles[1:]) if a["tick"] and b["tick"]]
    return statistics.median(gaps) if gaps else 1


def pick(segs, text, prefix, after=0, stalled=False):
    """The first instruction segment whose text starts with `prefix`."""
    for s in segs:
        if s[0] >= after and text[s[2]].startswith(prefix) and s[3] == stalled:
            return s
    sys.exit(f"no {'stalled ' if stalled else ''}instruction starting with '{prefix}' in the window")


def sliceWindow(origin, length, *lists):
    for values in lists:
        if origin + length > len(values):
            sys.exit(f"the window ({origin}+{length}) is longer than the trace ({len(values)} samples)")
    return [values[origin:origin + length] for values in lists]


def whole(x):
    return int(x) if float(x) == int(x) else x


# ------------------------------------------------------------------------- the traces


# the blocks of PioBlockDut that the figures look at (the Slot enum of PioEngineTb.cpp) and its settings in the Makefile
UART_TX = (3, 5)           # UartTx of pair 0 and pair 1; the UartRx of a pair is the next block
STALL_SLOT, SPI_SLOT = 8, 17
ENGINE_PARAMS = ("-GN_BLOCKS=19", "-GSM_IDS=64'h104000", "-GFIFO_LOG2=128'h22222222222224224444422222222222",
                 "-GRX_FIFO_LOG2=128'h22222222222222224444422222222222")


def slot(i, below="block"):
    return f"PioBlockDut.slot[{i}]" + (f".{below}" if below else "")


def engineTrace():
    sources = [sim / "PioBlockDut.sv"] + sorted(pio.glob("*.sv"))
    keep = [(slot(i, None), 0) for i in (*UART_TX, UART_TX[0] + 1, STALL_SLOT, SPI_SLOT)]
    return simulate("EngineTb", "PioBlockDut", sources, keep, cpp=sim / "PioEngineTb.cpp", params=ENGINE_PARAMS)


def uartLine(w, pair, t):
    """The UART line of one pair in PioUartLoopTest (bit 0 of its UartTx block's pins)."""
    value = w.at(w.find(slot(UART_TX[pair], "pins"), "pinsOut"), t)
    return int(value[-1]) if value != "x" else 0


def firstFall(line, after=1):
    return next(k for k in range(max(after, 1), len(line)) if line[k - 1] == 1 and line[k] == 0)


def meanTickGap(w, scope, clkScope):
    """Average number of clocks between ticks over a whole run."""
    eng = Engine(w, scope, clkScope)
    ticks = w.edges(eng.ids["tick"], "1")
    return (ticks[-1] - ticks[0]) / (len(ticks) - 1) / eng.periodPs, ticks, eng


# ----------------------------------------------------------------------------- UartTx


def uartTxFigure(w):
    scope = slot(UART_TX[0], "block.engine")
    eng = Engine(w, scope, slot(UART_TX[0]))
    pop = w.edges(w.find(scope, "txPop"), "1")[0]
    cycles = eng.cycles(pop - 5 * 10000, pop + 150 * 10000, ticksOnly=True)
    text = programLines("UartTx")
    line = [uartLine(w, 0, c["t"]) for c in cycles]
    first = next(k for k, c in enumerate(cycles) if c["txPop"])
    segs = segments(cycles, text)
    setLow, setX = pick(segs, text, "set pins, 0", first), pick(segs, text, "set x", first)
    out, jmp = pick(segs, text, "out pins", first), pick(segs, text, "jmp x--", first)
    setHigh = pick(segs, text, "set pins, 1", first)
    pull = next(s for s in segs if s[0] > setHigh[0] and text[s[2]].startswith("pull"))
    startBit, bit, stopBit = setLow[1] + setX[1], out[1] + jmp[1], setHigh[1] + pull[1]
    assert startBit == bit == stopBit, f"start {startBit}, data {bit} and stop {stopBit} bits differ"
    startEdge = setLow[0] + 1                       # a pin changes at the end of the cycle that wrote it
    assert line[startEdge - 1] == 1 and line[startEdge] == 0, "the start bit does not begin where the program says"
    cells = [(startEdge, startEdge + startBit, "start")]
    for i in range(8):
        a = startEdge + startBit + bit * i
        assert len(set(line[a:a + bit])) == 1, f"data bit {i} is not constant: {line[a:a + bit]}"
        cells.append((a, a + bit, f"D{i}={line[a]}"))
    stop = startEdge + startBit + 8 * bit
    assert set(line[stop:stop + stopBit]) == {1}, "the stop bit is not high"
    cells.append((stop, stop + stopBit, "stop"))
    byte = hexByte([line[startEdge + startBit + bit * i] for i in range(8)])
    origin = max(0, first - 4)
    n = stop + stopBit + 8 - origin
    cycles, line = sliceWindow(origin, n, cycles, line)
    shift = lambda k: k - origin
    divider = whole(clocksPerCycle(eng, cycles))
    d = Diagram(n, None, rulerEvery=bit, rulerOrigin=shift(startEdge))
    d.segments("instruction", segments(cycles, text))
    d.wave("tx pin", line)
    d.bus("x", [c["st"]["x"] for c in cycles], lambda v: str(v - (1 << 32) if v >= 1 << 31 else v))
    d.wave("TX FIFO empty", [1 if c["txEmpty"] else 0 for c in cycles])
    d.spans("frame", [(shift(a), shift(b), label) for a, b, label in cells])
    d.vlines([shift(startEdge), shift(stop + stopBit)])
    fact("uartTx.bitCycles", bit)
    return figure(d, "UartTx timing",
                  f"One byte (0x{byte:02X}) sent by <code>UartTx.pio</code> (engine at divider {divider}, so a PIO cycle is "
                  f"{'a clock' if divider == 1 else plural(divider, 'clock')}). Cycle 0 is the first cycle of the start bit. The <code>pull</code> "
                  f"that takes the byte from the FIFO executes {plural(startEdge - first, 'cycle')} earlier, and the line falls one cell after "
                  f"<code>{text[setLow[2]]}</code>, because a pin changes at the <em>end</em> of the cycle in which its instruction executes. "
                  f"Dashed boxes are cycles in which <code>pull</code> stalled on an empty FIFO. Each bit is {bit} cycles: the delay of {out[1] - 1} on "
                  f"<code>out</code> plus {plural(jmp[1], 'cycle')} of <code>jmp</code>; the start bit is {setLow[1]} + {setX[1]} and the stop bit is "
                  f"{setHigh[1]} + the {pull[1]} of the next <code>pull</code>.")


# ----------------------------------------------------------------------------- UartRx


def uartRxFigure(w):
    scope = slot(UART_TX[0] + 1, "block.engine")
    eng = Engine(w, scope, slot(UART_TX[0] + 1))
    cycles = eng.cycles(0, 10**12, ticksOnly=True)
    line = [uartLine(w, 0, c["t"]) for c in cycles]
    fall = firstFall(line)
    text = programLines("UartRx")
    ahead = cycles[fall:fall + 200]
    segs = segments(ahead, text)
    wait = pick(segs, text, "wait 0 pin 0")
    setX = pick(segs, text, "set x")
    samples = [s[0] for s in segs if text[s[2]].startswith("in ") and not s[3]][:8]
    assert len(samples) == 8, "fewer than eight samples in the window"
    gaps = {b - a for a, b in zip(samples, samples[1:])}
    assert len(gaps) == 1, f"the samples are not evenly spaced: {sorted(gaps)}"
    bit = gaps.pop()
    jmpPin = pick(segs, text, "jmp pin")
    push = next(k for k, c in enumerate(ahead) if c["rxPush"])
    seen = wait[0]                                   # the cycle in which the engine first sees the line low
    clk = whole(clocksPerCycle(eng, cycles))
    lead = min(6, fall)
    origin, n = fall - lead, lead + 10 * bit + 14
    cycles, line = sliceWindow(origin, n, cycles, line)
    fall = lead
    sync = [int(c["pinsSync"][-1]) for c in cycles]
    sampled = [fall + s for s in samples]
    byte = hexByte([sync[k] for k in sampled])
    d = Diagram(n, None, rulerEvery=bit, rulerOrigin=fall)
    d.segments("instruction", segments(cycles, text))
    d.wave("rx pin", line)
    d.wave("after 2 flops", sync)
    d.bus("x", [c["st"]["x"] for c in cycles], lambda v: str(v - (1 << 32) if v >= 1 << 31 else v))
    d.bus("ISR [31:24]", [c["st"]["isr"] >> 24 for c in cycles], lambda v: f"{v:02X}")
    d.marks("sample (in pins)", sampled)
    d.marks("push to RX FIFO", [k for k, c in enumerate(cycles) if c["rxPush"]])
    cellList = [(fall, fall + bit, "start")] + [(fall + bit * (i + 1), fall + bit * (i + 2), f"D{i}={sync[sampled[i]]}") for i in range(8)] + [(fall + 9 * bit, fall + 10 * bit, "stop")]
    d.spans("frame", cellList)
    d.vlines([fall, fall + 10 * bit])
    firstSample = samples[0] - seen
    stopCheck = jmpPin[0] - seen
    fact("uartRx.firstSample", firstSample)
    fact("uartRx.firstSampleBits", whole(firstSample / bit))
    fact("uartRx.stopCheck", stopCheck)
    fact("uartRx.stopCheckBits", whole(stopCheck / bit + 0))
    fact("uartRx.bitCycles", bit)
    fact("uartRx.setLength", setX[1])
    realGap, _, _ = meanTickGap(w, slot(UART_TX[1], "block.engine"), slot(UART_TX[1]))
    syncClocks = int(round(seen * clk))
    inBit = samples[0] - bit                       # how far into its bit the first sample lands
    fact("uartRx.sampleIntoBit", inBit)
    return figure(d, "UartRx timing",
                  f"<code>UartRx.pio</code> receiving the byte sent above (0x{byte:02X}), with the engine at divider {clk}. The line falls in cycle 0. "
                  f"The synchroniser delays it by {plural(syncClocks, 'clock')}, so <code>wait 0 pin 0</code> completes in cycle {seen}; "
                  f"<code>{text[setX[2]]}</code> takes the next {setX[1]} cycles and the first <code>in pins, 1</code> runs in cycle {samples[0]}, "
                  f"{plural(firstSample, 'cycle')} after the engine saw the edge ({firstSample / bit:g} bit times). After that each bit is {bit} cycles, "
                  f"so the samples (green) are {bit} cycles apart. The program is written as if the engine saw the edge at once, which would put the samples in the middle "
                  f"of the bits. At divider {clk} the two flops cost {plural(seen, 'whole PIO cycle')}, so the samples land {inBit} cycles into each {bit}-cycle bit. "
                  f"At a real baud divider ({realGap:.1f} clocks per PIO cycle) the same {syncClocks} clocks are {syncClocks / realGap:.2f} of a cycle. "
                  f"The byte appears in ISR bits 31:24 and is pushed in cycle {push} after the stop bit has been checked by <code>{text[jmpPin[2]]}</code> in cycle {jmpPin[0]}.")


# ----------------------------------------------------------------------------- ticks


def tickFigure(w):
    scope = slot(UART_TX[1], "block.engine")
    eng = Engine(w, scope, slot(UART_TX[1]))
    avgGap, tickTimes, _ = meanTickGap(w, scope, slot(UART_TX[1]))
    gaps = [round((b - a) / eng.periodPs) for a, b in zip(tickTimes, tickTimes[1:])]
    short, long_ = min(gaps), max(gaps)
    assert long_ == short + 1, f"tick gaps are {sorted(set(gaps))}, expected two neighbouring values"
    longShare = gaps.count(long_) / len(gaps)
    fracEstimate = round((avgGap - short) * 256)
    pop = w.edges(w.find(scope, "txPop"), "1")[0]
    cycles = eng.cycles(pop - 6 * 10000, pop + int(10.5 * long_) * 10000, ticksOnly=False)
    line = [uartLine(w, 1, c["t"]) for c in cycles]
    first = next(k for k, c in enumerate(cycles) if c["txPop"])
    text = programLines("UartTx")
    segs = segments(cycles, text)
    setLow = pick(segs, text, "set pins, 0", first)
    delay = max(c["st"]["delayCnt"] for c in cycles)
    d = Diagram(len(cycles), None, unit="clock", rulerEvery=short, rulerOrigin=first)
    d.segments("instruction", segs)
    d.wave("tick", [1 if c["tick"] else 0 for c in cycles])
    d.bus("delayCnt", [c["st"]["delayCnt"] for c in cycles])
    d.wave("tx pin", line)
    ticks = [k for k, c in enumerate(cycles) if c["tick"] and k >= first]
    d.spans("PIO cycles", [(a, b, str(b - a)) for a, b in zip(ticks, ticks[1:])][:9])
    fact("tick.shortGap", short)
    fact("tick.longGap", long_)
    fact("tick.averageGap", round(avgGap, 3))
    return figure(d, "Ticks and delays",
                  f"The same engine at the real UART divider, drawn per clock. The engine does something only on a <em>tick</em>; between ticks nothing changes. "
                  f"The ticks are {short} or {long_} clocks apart: over the whole run {longShare:.1%} of the gaps are the long ones and the average gap is {avgGap:.3f} clocks, "
                  f"which is {short} + {fracEstimate}/256 as set in the divider. An instruction with a delay, such as <code>{text[setLow[2]]}</code>, issues on one tick "
                  f"and then waits while <code>delayCnt</code> counts {delay}, {delay - 1}, &#8230; 0, one step per tick ({plural(delay + 1, 'tick')}, {setLow[1]} clocks in all). Cycle 0 is the <code>pull</code>.")


# ----------------------------------------------------------------------------- SPI


def spiFigure(w, mode):
    scope, spi = slot(SPI_SLOT, "block.engine"), slot(SPI_SLOT)
    eng = Engine(w, scope, spi)
    pins = slot(SPI_SLOT, "pins")
    pinsOut, pinsIn = w.find(pins, "pinsOut"), w.find(pins, "pinsIn")
    ids = {"mosi": bitSignal(w, pinsOut, lambda v: v & 1), "sck": bitSignal(w, pinsOut, lambda v: v >> 1 & 1),
           "miso": bitSignal(w, pinsIn, lambda v: v >> 2 & 1)}
    # the runs of the test are the times the block is enabled: the first is mode 0 and the second mode 1, both at divider 4
    starts = w.edges(w.find(slot(SPI_SLOT, "block"), "enable"), "1")
    runStart, runEnd = starts[mode], starts[mode + 1] if mode + 1 < len(starts) else 10**15
    cycles = eng.cycles(0, 10**15, ticksOnly=True)
    sck = [int(w.at(ids["sck"], c["t"])) for c in cycles]
    rises = [k for k in range(1, len(cycles)) if sck[k - 1] == 0 and sck[k] == 1 and runStart <= cycles[k]["t"] < runEnd]
    period = {b - a for a, b in zip(rises[:8], rises[1:8])}
    assert len(period) == 1, f"SCK period is not constant: {sorted(period)}"
    period = period.pop()
    r0 = rises[0]
    high = next(k for k in range(r0, len(sck)) if sck[k] == 0) - r0
    low = period - high
    cellStart = r0 - (low if mode == 0 else 0)     # the bit is on MOSI from the SCK fall (mode 0) or rise (mode 1)
    lead = min(6, cellStart)
    origin = cellStart - lead
    n = lead + 8 * period + 6
    cycles, sck = sliceWindow(origin, n, cycles, sck)
    mosi = [int(w.at(ids["mosi"], c["t"])) for c in cycles]
    miso = [int(w.at(ids["miso"], c["t"])) for c in cycles]
    text = programLines("SpiCpha0" if mode == 0 else "SpiCpha1")
    segs = segments(cycles, text)
    writes = [s[0] for s in segs if text[s[2]].split(" ")[0] in ("out", "mov") and "x," not in text[s[2]] and not s[3]]
    reads = [s[0] for s in segs if text[s[2]].startswith("in ") and not s[3]]
    cells = []
    for i in range(8):
        a = lead + period * i
        assert len(set(mosi[a:a + period])) == 1, f"mode {mode} bit {i} is not constant: {mosi[a:a + period]}"
        cells.append((a, a + period, mosi[a]))
    byte = hexByte([c[2] for c in reversed(cells)])
    divider = whole(clocksPerCycle(eng, cycles))
    d = Diagram(n, None, rulerEvery=period, rulerOrigin=lead)
    d.segments("instruction", segs)
    d.wave("SCK", sck)
    d.wave("MOSI", mosi)
    d.wave("MISO", miso)
    d.marks("MOSI written" if mode == 0 else "MOSI written (mov)", writes)
    d.marks("MISO read (in)", reads)
    d.spans("MOSI bit", [(a, b, f"D{7 - i}={v}") for i, (a, b, v) in enumerate(cells)])
    d.vlines([lead, lead + 8 * period])
    if facts.get("spi.bitCycles", period) != period:
        sys.exit("the two SPI modes have different bit times")
    fact("spi.bitCycles", period)
    fact(f"spi{mode}.bitCycles", period)
    fact(f"spi{mode}.sckHigh", high)
    fact(f"spi{mode}.sckLow", low)
    common = f"at divider {divider}, so each PIO cycle is {plural(divider, 'clock')} and each bit takes {period} PIO cycles ({low} with SCK low, {high} high). "
    if mode == 0:
        caption = (f"<code>SpiCpha0.pio</code> {common}<code>{text[0]}</code> puts the next MOSI bit on the pin <em>while SCK goes low</em>; "
                   f"{plural(low, 'cycle')} later <code>{text[1]}</code> raises SCK and reads MISO. The slave samples MOSI on the rising edge, which is "
                   f"{plural(low, 'cycle')} after the bit appeared, so the bit is stable when it is sampled. The data is 0x{byte:02X}.")
    else:
        caption = (f"<code>SpiCpha1.pio</code> {common}<code>{text[0]}</code> takes the next bit from the OSR (this is where an empty FIFO stalls, with SCK low). "
                   f"<code>{text[1]}</code> then raises SCK and presents the bit in the same cycle, so data changes on the rising edge, and "
                   f"<code>{text[2]}</code> lowers SCK and reads MISO. The slave samples MOSI on the falling edge, {plural(high, 'cycle')} "
                   f"({high / period:.0%} of a bit) after it appeared. The data is 0x{byte:02X}.")
    return figure(d, f"SPI mode {mode} timing", caption)


# ----------------------------------------------------------------------------- I2C


I2C_PARAMS = ["-GN_PADS=2"]   # PioLoadCoreDut as PioI2cTb builds it (Makefile)
I2C_WINDOW_NS = 11166000       # where the recording of the I2C test starts, a little before its first transaction (in ns)


def i2cTrace():
    sources = [sim / "PioLoadCoreDut.sv", root / "Fpga" / "PioPads.sv"] + sorted(pio.glob("*.sv"))
    # the first transaction of PioI2cTb starts at about 11.187 ms: 9.711 ms, and 1.476 ms more since the load frame has 17 more bytes (the CRC settings)
    return simulate("I2cWin", "PioLoadCoreDut", sources,
                    [("PioLoadCoreDut.core.slice0.block.engine", 1), ("PioLoadCoreDut.core.slice0.block.engine.execute", 1), ("PioLoadCoreDut.bus", 0)],
                    window=(I2C_WINDOW_NS, 90000), cpp=sim / "PioI2cTb.cpp", params=I2C_PARAMS)


def i2cBus(w, t, ident):
    value = w.at(ident, t).rjust(2, "0").replace("x", "1").replace("z", "1")
    return int(value[0]), int(value[1])        # SCL, SDA


def i2cData(w):
    scope = "PioLoadCoreDut.core.slice0.block.engine"
    eng = Engine(w, scope, scope)
    ident = w.names["PioLoadCoreDut.bus"][0]
    cycles = eng.cycles(I2C_WINDOW_NS * 1000, (I2C_WINDOW_NS + 90000) * 1000, ticksOnly=True)
    scl, sda = zip(*[i2cBus(w, c["t"], ident) for c in cycles])
    start = next(k for k in range(1, len(cycles)) if scl[k] == 1 and sda[k - 1] == 1 and sda[k] == 0)
    rises = [k for k in range(start, len(cycles)) if scl[k] == 1 and scl[k - 1] == 0]
    falls = [k for k in range(start, len(cycles)) if scl[k] == 0 and scl[k - 1] == 1]
    return eng, cycles, list(scl), list(sda), start, rises, falls


def i2cBitCycles(rises):
    """(data bit period, SCL-rise gap from an ACK slot to the next byte), both measured and checked for constancy."""
    gaps = [b - a for a, b in zip(rises[:18], rises[1:18])]
    data = {g for j, g in enumerate(gaps) if j % 9 != 8}
    ack = {g for j, g in enumerate(gaps) if j % 9 == 8}
    assert len(data) == 1 and len(ack) == 1, f"I2C SCL rise gaps are not regular: data {sorted(data)}, after ACK {sorted(ack)}"
    return data.pop(), ack.pop()


def i2cOverviewFigure(w):
    eng, cycles, scl, sda, start, rises, falls = i2cData(w)
    bitsShown, lead = 18, 8
    bit, ackGap = i2cBitCycles(rises)
    origin = start - lead
    n = lead + (falls[bitsShown] - start) + 14
    c, s1, s2 = sliceWindow(origin, n, cycles, scl, sda)
    rel = lambda k: k - origin
    d = Diagram(n, None, rulerEvery=bit, rulerOrigin=rel(start))
    d.wave("SCL", s1)
    d.wave("SDA", s2)
    cells, bytesShown, bound = [], [], [rel(start)]
    for j in range(bitsShown):
        a = bound[-1]
        b = rel(falls[j + 1]) + 1
        bound.append(b)
        value = s2[rel(rises[j])]
        if j % 9 == 8:
            assert value == 0, f"byte {j // 9} was not acknowledged"
            label = "ACK"
        else:
            label = str(value)
        cells.append((a, b, label))
    values = []
    for byte in range(bitsShown // 9):
        value = hexByte([s2[rel(rises[byte * 9 + j])] for j in range(7, -1, -1)])
        values.append(value)
        text = f"address 0x{value >> 1:02X}, {'read' if value & 1 else 'write'} (0x{value:02X})" if byte == 0 else f"data 0x{value:02X}"
        bytesShown.append((bound[byte * 9], bound[byte * 9 + 9], text))
    d.spans("bit", [(rel(start), rel(start) + 1, "")] + cells)
    d.spans("byte", bytesShown)
    d.marks("START", [rel(start)])
    d.vlines([rel(start)])
    fact("i2c.bitCycles", bit)
    fact("i2c.ackGapCycles", ackGap)
    addr = values[0] >> 1
    return figure(d, "I2C write transaction",
                  f"The first transaction of the I2C test: the master writes the byte 0x{values[1]:02X} to the device at address 0x{addr:02X} "
                  f"(in this test the byte is a register pointer). A START is SDA falling while SCL is high. Each byte is eight bits, most significant first, "
                  f"plus a ninth ACK slot in which the slave pulls SDA low (it did in each of the {bitsShown // 9} bytes shown). SDA only changes while SCL is low. The eight data bits and the ACK slot follow each other every {bit} PIO cycles, "
                  f"which is what the delays in <code>I2c.pio</code> add up to. After the ACK slot the program has to unpack the next record, so the first SCL rise of the next byte "
                  f"comes {ackGap} cycles after the ACK's, not {bit}.")


def i2cZoomFigure(w):
    eng, cycles, scl, sda, start, rises, falls = i2cData(w)
    bit, _ = i2cBitCycles(rises)
    text = programLines("I2c")
    allSegs = segments(cycles, text)
    first = next(s[0] for s in allSegs if text[s[2]].startswith("out pindirs") and not s[3] and s[0] > falls[2])
    n = 2 * bit + 4
    c, s1, s2 = sliceWindow(first, n, cycles, scl, sda)
    sync = [int(x["pinsSync"].rjust(2, "0")[-2]) for x in c]       # SCL (pin 1) after the two flops
    segs = segments(c, text)
    reads = [s[0] for s in segs if text[s[2]].startswith("in ")]
    d = Diagram(n, None, rulerEvery=8, rulerOrigin=0)
    d.segments("instruction", segs)
    d.wave("SCL", s1)
    d.wave("SCL after 2 flops", sync)
    d.wave("SDA", s2)
    d.marks("SDA read (in)", reads)
    d.spans("bit", [(0, bit, f"bit with SDA = {s2[bit // 2]}"), (bit, 2 * bit, f"bit with SDA = {s2[bit + bit // 2]}")])
    d.vlines([0, bit, 2 * bit])
    # the five instructions of the first bit, with their measured lengths
    role = {"out": "sets SDA", "nop": "raises SCL", "wait": "waits until SCL really is high, which is what lets a slave stretch the clock",
            "in": "reads SDA in the middle of the SCL pulse", "jmp": "lowers SCL"}
    parts, total = [], 0
    for s in segs:
        if s[0] >= bit:
            break
        word = text[s[2]].split(" ")[0]
        assert word in role, f"unexpected instruction in the bit loop: {text[s[2]]}"
        parts.append(f"<code>{text[s[2]]}</code> ({plural(s[1], 'cycle')}) {role[word]}")
        total += s[1]
    assert total == bit, f"the instructions add up to {total} cycles, a bit is {bit}"
    sclRise = next(k for k in range(n) if s1[k] == 1)
    sclHigh = next(k for k in range(sclRise, n) if s1[k] == 0) - sclRise
    readAt = reads[0]
    lag = next(k for k in range(n) if sync[k] == 1) - sclRise
    cpc = whole(clocksPerCycle(eng, cycles))
    fact("i2c.highCycles", sclHigh)
    return figure(d, "One I2C bit",
                  f"Two bits of the address byte at cycle resolution. One bit is {len(parts)} instructions that add up to {total} cycles: " + ", ".join(parts[:-1]) +
                  f", and {parts[-1]}. SCL stays high for {sclHigh} cycles and the read happens {readAt - sclRise} cycles after it rose. SDA changes while SCL is low, "
                  f"and the clock the engine sees is {plural(int(lag * cpc), 'clock')} late because of the synchroniser, which at this divider is {plural(lag, 'PIO cycle')}.")


# ----------------------------------------------------------------------------- autopush stall


def stallFigures(w):
    scope = slot(STALL_SLOT, "block.engine")
    eng = Engine(w, scope, slot(STALL_SLOT), extra={"rxFull": (scope, "rxFull"), "rxLevel": (scope + ".execute", "rxLevel")})
    cycles = eng.cycles(0, 10**12, ticksOnly=True)
    text = ["in pins, 8", "jmp 0"]
    stalls = [k for k, c in enumerate(cycles) if c["stall"]]
    k0 = stalls[0]
    runEnd = next(k for k in range(k0, len(cycles)) if not cycles[k]["stall"])
    release = next(k for k, c in enumerate(cycles) if c["rxPush"] and k > k0 + 20)
    assert release >= runEnd, "the first stall run does not end in a push"
    stalledFor = runEnd - k0
    pushesBefore = sum(1 for c in cycles[:k0] if c["rxPush"])
    levels = [int(c["rxLevel"], 2) for c in cycles[:release + 2]]
    capacity = max(levels)
    heldIsr, heldCount = cycles[k0 + 1]["st"]["isr"], cycles[k0 + 1]["st"]["isrCount"]
    assert all(cycles[k]["st"]["isr"] == heldIsr and cycles[k]["st"]["isrCount"] == heldCount for k in range(k0 + 1, runEnd)), \
        "the ISR changes while the IN is stalled"
    pushed = int(cycles[release]["rxPushData"], 2) if cycles[release]["rxPushData"] != "x" else -1
    bitsPerIn = cycles[k0]["instr"] & 0x1F or 32
    pushIndices = [k for k, c in enumerate(cycles[:k0]) if c["rxPush"]]
    insBetween = (pushIndices[1] - pushIndices[0]) // len(text)
    threshold = bitsPerIn * insBetween
    levelAfterPop = int(cycles[release]["rxLevel"], 2)

    def diagram(a, b, origin):
        c = cycles[a:b]
        d = Diagram(len(c), 22, rulerEvery=4, rulerOrigin=origin - a)
        d.segments("instruction", segments(c, text))
        d.bus("RX FIFO level", [int(x["rxLevel"], 2) for x in c])
        d.bus("ISR", [x["st"]["isr"] for x in c], lambda v: f"{v:08X}")
        d.bus("isrCount", [x["st"]["isrCount"] for x in c])
        d.marks("push to RX FIFO", [k for k, x in enumerate(c) if x["rxPush"]])
        return d

    first = diagram(0, k0 + 10, 0)
    gap = release - 8
    second = diagram(gap, release + 8, gap)
    fact("stall.cycles", stalledFor)
    fact("stall.fifoDepth", capacity)
    return (figure(first, "Autopush filling the RX FIFO",
                   f"The test program is <code>{text[0]}</code> and <code>{text[1]}</code> with autopush at {threshold} bits, so every {plural(insBetween, '<code>IN</code>')} completes a word and pushes it "
                   f"(the pins are held at one value, so every word is the same). Nobody reads the RX FIFO, so after {pushesBefore} pushes it is full (level {capacity}) and the next "
                   f"<code>IN</code> that would push <em>stalls</em> (dashed). Look at the ISR: it stays at 0x{heldIsr:08X} and <code>isrCount</code> stays at {heldCount}. "
                   f"The stalled <code>IN</code> shifts nothing.")
            + figure(second, "Autopush released",
                     f"After {stalledFor} cycles of stalling (cycle 0 here is 8 cycles before the release) the CPU pops one word. The level drops to {levelAfterPop}, "
                     f"the stalled <code>IN</code> is retried and now shifts once and pushes: the word is 0x{pushed:08X} and the ISR is cleared. "
                     f"An engine that shifted on every stalled cycle would push a corrupted word; <code>PioAutopushStallTest</code> checks every word."))


# ----------------------------------------------------------------------------- synchroniser


def syncFigure(w):
    scope = slot(UART_TX[0] + 1, "block.engine")
    eng = Engine(w, scope, slot(UART_TX[0] + 1))
    cycles = eng.cycles(0, 10**12, ticksOnly=True)
    line = [uartLine(w, 0, c["t"]) for c in cycles]
    fall = firstFall(line)
    lead = min(3, fall)
    text = programLines("UartRx")
    segs = segments(cycles[fall - lead:fall - lead + 14], text)
    done = next(s[0] for s in segs if text[s[2]].startswith("wait 0") and not s[3]) - lead
    flops = [int(c["pinsSync"][-1]) for c in cycles]
    lag = next(k for k in range(fall, len(flops)) if flops[k] == 0) - fall
    assert done == lag, f"the wait completes {done} cycles after the edge but the flops lag by {lag}"
    cpc = whole(clocksPerCycle(eng, cycles))
    c, line = sliceWindow(fall - lead, 14, cycles, line)
    d = Diagram(len(c), 44, unit="clock", rulerEvery=1, rulerOrigin=lead)
    d.segments("instruction", segs)
    d.wave("rx pin", line)
    d.wave("after 2 flops", [int(x["pinsSync"][-1]) for x in c])
    fact("sync.lagClocks", int(lag * cpc))
    return figure(d, "Input synchroniser",
                  f"The start bit of a UART frame reaches <code>wait 0 pin 0</code>. The pin goes through two flip-flops, so the engine sees the falling edge "
                  f"{plural(int(lag * cpc), 'clock')} after it happened. The <code>wait</code> is stalled (dashed) until then and completes in the first clock in which the synchronised "
                  f"pin is low. Here the divider is {cpc}, so a clock is {'a' if cpc == 1 else plural(cpc, 'clock') + ' of a'} PIO cycle and the delay is {plural(lag, 'PIO cycle')}.")


# ----------------------------------------------------------------------------- HostUartRx


def hostRxTrace():
    # the C++ testbench, driving HostUartRxDut
    return simulate("HostRx", "HostUartRxDut", [sim / "HostUartRxDut.sv", pio / "HostUartRx.sv"],
                    [("HostUartRxDut", 1), ("HostUartRxDut.dut", 1)], cpp=sim / "HostUartRxTb.cpp")


def hostRxFigure(w):
    top, scope = "HostUartRxDut", "HostUartRxDut.dut"
    clk = w.find(top, "clk")
    ids = {k: w.find(scope, k) for k in ("state", "cnt", "rxSync")}
    rx = w.find(top, "rx")
    valid = w.find(top, "valid")
    bitClocks = int(w.changes[w.names[scope + ".CLKS_PER_BIT"][0]][1][0], 2)
    edges = w.edges(clk, "1")
    clockPs = statistics.median(b - a for a, b in zip(edges[:200], edges[1:200]))
    fallsRx = [t for t, v in zip(*w.changes[rx]) if v == "0"]
    # the third frame of the first test is sent back to back with the first: its start bit is two frames after the first
    firstEdge = fallsRx[0]
    frameClocks = 10 * bitClocks
    start = firstEdge + int(2 * frameClocks * clockPs)
    first = next(k for k, t in enumerate(edges) if t >= start) - 4
    n = 4 + frameClocks + 40
    samples = edges[first:first + n]
    names = {0: "IDLE", 1: "START", 2: "DATA", 3: "STOP", 4: "WAIT_HIGH"}
    state = [int(w.at(ids["state"], t), 2) for t in samples]
    line = [int(w.at(rx, t)) for t in samples]
    sync = [int(w.at(ids["rxSync"], t)) for t in samples]
    cnt = [int(w.at(ids["cnt"], t), 2) for t in samples]
    delivered = [int(w.at(valid, t)) for t in samples]       # a byte is on the output in this clock
    shifts = [k for k in range(n) if state[k] == 2 and cnt[k] == 0]
    done = [k for k in range(1, n) if delivered[k - 1]]       # the clock after it was output (a testbench counter would step here)
    edge = next(k for k in range(1, n) if line[k - 1] == 1 and line[k] == 0)
    assert len(shifts) == 8 and {b - a for a, b in zip(shifts, shifts[1:])} == {bitClocks}, "the samples are not one bit apart"
    startRun = next(k for k in range(n) if state[k] == 1)
    startLen = next(k for k in range(startRun, n) if state[k] != 1) - startRun
    stopCheck = next(k for k in range(n) if state[k] == 3 and cnt[k] == 0)
    byte = hexByte([sync[k] for k in shifts])
    d = Diagram(n, None, unit="clock", rulerEvery=bitClocks, rulerOrigin=edge)
    d.wave("rx pin", line)
    d.wave("after 2 flops", sync)
    d.bus("state", state, lambda v: names.get(v, "?"))
    d.marks("sample", shifts)
    d.marks("byte out", done)
    cells = [(edge, edge + bitClocks, "start")] + [(edge + bitClocks * (i + 1), edge + bitClocks * (i + 2), f"D{i}") for i in range(8)] + [(edge + 9 * bitClocks, edge + frameClocks, "stop")]
    d.spans("frame", cells)
    d.vlines([edge, edge + frameClocks])
    fact("hostRx.clocksPerBit", bitClocks)
    fact("hostRx.startClocks", startLen)
    return figure(d, "HostUartRx timing",
                  f"<code>HostUartRx</code> receiving 0x{byte:02X} at {CLOCK_HZ // 1_000_000} MHz and 115200 baud: {bitClocks} clocks per bit. The falling edge takes {startRun - edge} clocks to move the receiver out of "
                  f"<code>ST_IDLE</code> (two flops), <code>ST_START</code> lasts {startLen} clocks (about half a bit) and checks that the line is still low (the glitch filter), and then "
                  f"<code>ST_DATA</code> samples every {bitClocks} clocks. The first sample is {shifts[0] - edge} clocks after the edge, {shifts[0] - edge - bitClocks} clocks into its bit "
                  f"(a bit is {bitClocks}), and every later sample sits at the same place. <code>ST_STOP</code> checks the stop bit in clock {stopCheck - edge} and the byte leaves "
                  f"{plural(done[0] - stopCheck, 'clock')} later. The marks are drawn on the clock in which the sample is taken.")


# ----------------------------------------------------------------------------- a session


def decodeUart(w, name, window):
    ident = w.names["PioLoadCoreDut." + name][0]
    bit = 1e12 / 115200
    out, last = [], -1
    times, values = w.changes[ident]
    for t, v, before in zip(times, values, values[:1] + values):
        # a start bit is a falling edge (a line that is 0 from the start, before reset, is no frame)
        if v != "0" or before != "1" or t < last or not (window[0] <= t <= window[1]):
            continue
        value = 0
        for k in range(8):
            value |= (1 if w.at(ident, int(t + bit * (1.5 + k))) == "1" else 0) << k
        out.append((t, value))
        last = t + bit * 9.5
    return out


def frames(bytesList):
    """Group decoded bytes into (start ps, end ps, label) frames."""
    out, i = [], 0
    bit = 1e12 / 115200
    while i + 3 < len(bytesList):
        t0, _ = bytesList[i]
        kind, count = bytesList[i + 2][1], bytesList[i + 3][1]
        size = {TYPE_LOAD: 4 + HEADER_BYTES + 2 * count + 1, TYPE_DATA: 4 + 4 * count + 1, RESP_ACK: 6, RESP_DATA: 4 + 4 * count + 1}.get(kind)
        if size is None or i + size > len(bytesList):
            break
        label = {TYPE_LOAD: f"load frame, {count} words", TYPE_DATA: f"data frame, {count} words", RESP_ACK: "ack", RESP_DATA: f"RX data, {count} words"}[kind]
        if kind == RESP_ACK:
            label = f"ack {bytesList[i + 4][1]}"
        out.append((t0, bytesList[i + size - 1][0] + int(10 * bit), label))
        i += size
    return out


def sessionTrace():
    sources = [sim / "PioLoadCoreDut.sv", root / "Fpga" / "PioPads.sv"] + sorted(pio.glob("*.sv"))
    return simulate("I2cUart", "PioLoadCoreDut", sources, [("PioLoadCoreDut.uartRx", 0), ("PioLoadCoreDut.uartTx", 0), ("PioLoadCoreDut.bus", 0)],
                    cpp=sim / "PioI2cTb.cpp", params=I2C_PARAMS)


def sessionFigure(w):
    everything = (0, 10**15)
    hostBytes = decodeUart(w, "uartRx", everything)
    hostFrames, fpgaFrames = frames(hostBytes), frames(decodeUart(w, "uartTx", everything))
    dataFrames = [f for f in hostFrames if f[2].startswith("data frame")]
    acks = [f for f in fpgaFrames if f[2].startswith("ack")]
    d1, d2 = dataFrames[0], dataFrames[1]
    ackLoad = acks[0]
    ack1 = next(a for a in acks if a[0] > d1[0])
    ack2 = next(a for a in acks if a[0] > d2[0])
    rxData = next(f for f in fpgaFrames if f[2].startswith("RX data") and f[0] > ack1[0])
    step = 2.5e7                                                  # ps: one cell is 25 us
    lo = ackLoad[0] - 2e8
    hi = ack2[1] + 3e8
    n = int((hi - lo) / step)
    cell = lambda t: int((t - lo) / step)

    def lane(items):
        return [(cell(a), max(1, cell(b) - cell(a)), 0, False, label) for a, b, label in items if lo <= a < hi]
    bus = w.names["PioLoadCoreDut.bus"][0]
    busy = [0] * n
    busTimes = [t for t in w.changes[bus][0] if lo <= t < hi]
    for t in busTimes:
        busy[cell(t)] = 1
    byteUs = statistics.median(b - a for (a, _), (b, _) in zip(hostBytes[10:40], hostBytes[11:41])) / 1e6
    ackBeforeEnd = (d1[1] - ack1[0]) / 1e6                       # the ack starts before the frame's last stop bit has ended
    busStart = (min(t for t in busTimes if t >= d1[0]) - ack1[0]) / 1e6
    rxGap = (rxData[0] - ack1[1]) / 1e6
    overlap = min(rxData[1], d2[1]) - max(rxData[0], d2[0])
    assert 0 < ackBeforeEnd < byteUs / 10, f"the ack starts {ackBeforeEnd} us before the end of the frame, which is not within its stop bit"
    assert abs(busStart) < 50, f"the I2C bus starts {busStart} us from the acknowledgement"
    assert abs(rxGap) < 5, f"the RX data starts {rxGap} us from the end of the acknowledgement"
    assert ack1[0] < rxData[0], "the acknowledgement is not sent before the RX data"
    assert overlap > 0, "the RX data and the next data frame do not overlap in time"
    d = Diagram(n, None, unit="cell of 25 µs", rulerEvery=40, rulerOrigin=0)
    d.segments("host to FPGA", lane(hostFrames))
    d.segments("FPGA to host", lane(fpgaFrames))
    d.wave("I2C bus active", busy)
    fact("session.byteMicroseconds", round(byteUs, 1))
    return figure(d, "A session on the wire",
                  f"A stretch of the I2C test on the two UART wires of the host link (time runs left to right, one cell is 25 &micro;s, a byte takes {byteUs:.0f} &micro;s). "
                  f"The host sends a data frame. The FPGA starts its acknowledgement {ackBeforeEnd:.0f} &micro;s before the frame's last stop bit has ended, as soon as the receiver has taken the checksum byte "
                  f"(from the middle of its stop bit) and the checksum is good, and the I2C transaction starts {abs(busStart):.1f} &micro;s {'after' if busStart >= 0 else 'before'} the acknowledgement does. "
                  f"The words that the engine pushes come back as <em>RX data</em>, which follows the acknowledgement back to back (a gap of {abs(rxGap):.1f} &micro;s). "
                  f"That RX data and the next data frame (host to FPGA) overlap for {overlap / 1e6:.0f} &micro;s, because the two wires are independent, "
                  f"but the acknowledgement of the first frame is always sent first.")



# ------------------------------------------------------------------------- PS/2 and SWD


def lineIndex(name, prefix, after=0):
    """Address of the first instruction of a .pio program whose text starts with `prefix`."""
    for i, line in enumerate(programLines(name)):
        if i >= after and line.startswith(prefix):
            return i
    sys.exit(f"no instruction starting with '{prefix}' in {name}.pio")


def busPair(w, t, ident):
    """(pad 0, pad 1) of a two-pad bus just before time t."""
    value = w.at(ident, t).rjust(2, "0").replace("x", "1").replace("z", "1")
    return int(value[1]), int(value[0])


def twoStageTrace(nPads, name, find, lead, length, extraScopes=()):
    """Run a loader testbench twice: once with only the bus (to find the event), then dumping the engine around it.
    The testbench is Fpga/Sim/Pio<name>Tb.cpp (which has the model of the device), its top level PioLoadCoreDut with
    nPads pads."""
    tb = "PioLoadCoreDut"
    sources = [sim / f"{tb}.sv", root / "Fpga" / "PioPads.sv"] + sorted(pio.glob("*.sv"))
    cpp = sim / f"Pio{name}Tb.cpp"
    params = [f"-GN_PADS={nPads}"]
    bus = f"{tb}.bus"
    first = simulate(f"{name}Bus", tb, sources, [(bus, 0)], cpp=cpp, params=params)
    t0 = find(first, first.names[bus][0])
    scopes = [(f"{tb}.core.slice0.block.engine", 1), (f"{tb}.core.slice0.block.engine.execute", 1), (bus, 0)] + list(extraScopes)
    w = simulate(f"{name}Win", tb, sources, scopes, window=(t0 // 1000 - lead, length), cpp=cpp, params=params)
    w.t0, w.lead, w.length = t0, lead, length
    return w


def ps2Trace():
    def find(w, ident):
        times, values = w.changes[ident]
        return next(t for t, v, prev in zip(times[1:], values[1:], values) if v == "10" and prev == "11")   # CLK pulled low, DATA idle
    return twoStageTrace(2, "Ps2", find, lead=30000, length=1040000)


def ps2Phase(pc, bounds):
    names = ("poll", "TX FIFO check", "hold CLK low", "request to send", "shift out", "wait for ack", "marker")
    k = sum(pc >= b for b in bounds)
    return names[k]


def ps2SendFigure(w):
    scope = "PioLoadCoreDut.core.slice0.block.engine"
    eng = Engine(w, scope, scope)
    ident = w.names["PioLoadCoreDut.bus"][0]
    cycles = eng.cycles(w.t0 - w.lead * 1000, w.t0 + (w.length - w.lead) * 1000, ticksOnly=True)
    clk, data = zip(*[busPair(w, c["t"], ident) for c in cycles])
    n = len(cycles)
    us = statistics.median(b["t"] - a["t"] for a, b in zip(cycles, cycles[1:])) / 1e6        # microseconds per sample
    k0 = next(k for k in range(1, n) if clk[k] == 0 and clk[k - 1] == 1)
    kr = next(k for k in range(k0, n) if data[k] == 0)          # DATA pulled low: the request to send; CLK is released at the same moment
    assert clk[kr] == 0, "the keyboard did not start clocking at once"      # a 1 us glitch of CLK high is shorter than one sample
    falls = [kr] + [k for k in range(kr + 1, n) if clk[k] == 0 and clk[k - 1] == 1]     # the first device clock starts where the request does
    rises = [k for k in range(kr, n) if clk[k] == 1 and clk[k - 1] == 0]
    assert len(falls) >= 11 and len(rises) >= 10, "the device did not clock the whole byte in the window"
    values = [data[r] for r in rises[:10]]
    byte = hexByte(values[:8])
    assert sum(values[:9]) % 2 == 1 and values[9] == 1, "parity or stop bit wrong"
    ackStart = next(k for k in range(rises[9], n) if data[k] == 0)
    ackEnd = next(k for k in range(ackStart, n) if data[k] == 1)
    assert falls[10] > ackStart, "the acknowledge bit was not clocked after DATA went low"
    bounds = [lineIndex("Ps2", p) for p in ("set x, 0", "set pindirs, 0b10", "set pindirs, 0b01", "wait 0 gpio 0", "wait 0 gpio 1", "mov isr")]
    bounds[3] = lineIndex("Ps2", "wait 0 gpio 0", after=bounds[2])
    phases, start = [], 0
    for k in range(1, n + 1):
        if k == n or ps2Phase(cycles[k]["st"]["pc"], bounds) != ps2Phase(cycles[start]["st"]["pc"], bounds):
            label = ps2Phase(cycles[start]["st"]["pc"], bounds)
            phases.append((start, k, label if (k - start) * us >= 60 else ""))
            start = k
    d = Diagram(n, None, unit="microsecond", rulerEvery=100, rulerOrigin=k0 % 100)
    d.spans("program is in", phases)
    d.wave("CLK (pad 0)", clk)
    d.wave("DATA (pad 1)", data)
    items = [(k0, kr, "CLK held low")]
    for j in range(10):
        name = f"d{j}" if j < 8 else ("parity" if j == 8 else "stop")
        items.append((falls[j], falls[j + 1], f"{name}={values[j]}"))
    items.append((falls[10], ackEnd, "ack"))
    d.spans("bit", items)
    d.marks("device reads DATA", rises[:10])
    d.vlines([k0, kr])
    inhibit = fact("ps2.inhibitUs", round((kr - k0) * us))
    period = fact("ps2.clockPeriodUs", round((falls[1] - falls[0]) * us))
    return figure(d, "PS/2 host sends one byte",
                  f"The first byte the host sends in the PS/2 test, 0x{byte:02X} (keyboard reset). The program holds CLK low for {inhibit} us, then pulls DATA low while it "
                  f"releases CLK; that is the request to send. From then on the keyboard owns the clock ({period} us per clock) and the program "
                  f"changes DATA while CLK is low: eight data bits least significant first, an odd parity bit and a stop bit. The keyboard reads each one on the rising "
                  f"edge (marks). It acknowledges by pulling DATA low for one more clock; the program waits for that, for DATA and CLK to be released, "
                  f"and only then pushes its 0xFFFFFFFF marker. One sample is {round(us, 2):g} us, one PIO cycle at a clock divider of {CLOCK_HZ // 1_000_000}.")


def swdTrace():
    request = [1, 0, 1, 0, 0, 1, 0, 1]            # read of DP register 0 (DPIDR): start, DP, read, A[2:3] = 0, parity 1, stop, park

    def find(w, ident):
        times, values = w.changes[ident]
        samples = []
        for t, v in zip(times[1:], values[1:]):
            if busPair(w, t + 1, ident)[0] == 1 and busPair(w, t - 1, ident)[0] == 0:       # SWCLK rises
                samples.append((t, busPair(w, t - 1, ident)[1]))
        bits = [b for _, b in samples]
        i = next(i for i in range(len(bits) - 8) if bits[i:i + 8] == request)
        return samples[i][0]
    return twoStageTrace(2, "Swd", find, lead=5000, length=20000,
                         extraScopes=[("PioLoadCoreDut.pins", 0)])


def swdFigure(w):
    scope = "PioLoadCoreDut.core.slice0.block.engine"
    eng = Engine(w, scope, scope, extra={"dir": ("PioLoadCoreDut.pins", "pinsDir")})
    ident = w.names["PioLoadCoreDut.bus"][0]
    cycles = eng.cycles(w.t0 - w.lead * 1000, w.t0 + (w.length - w.lead) * 1000, ticksOnly=True)
    clk, dio = zip(*[busPair(w, c["t"], ident) for c in cycles])
    driven = [int(c["dir"].replace("x", "0").replace("z", "0"), 2) >> 1 & 1 for c in cycles]
    n = len(cycles)
    text = programLines("Swd")
    rises = [k for k in range(1, n) if clk[k] == 1 and clk[k - 1] == 0]
    falls = [k for k in range(1, n) if clk[k] == 0 and clk[k - 1] == 1]
    first = next(i for i, r in enumerate(rises) if dio[r - 1] == 1 and [dio[q - 1] for q in rises[i:i + 8]] == [1, 0, 1, 0, 0, 1, 0, 1])
    bitRises = rises[first:first + 12]
    assert len(bitRises) == 12, "the window ends before the acknowledge"
    gaps = {b - a for a, b in zip(bitRises[:8], bitRises[1:8])}
    assert len(gaps) == 1, f"the SWCLK period is not constant: {sorted(gaps)}"
    period = gaps.pop()
    ack = [dio[r - 1] for r in bitRises[9:12]]
    codes = {(1, 0, 0): "OK", (0, 1, 0): "WAIT", (0, 0, 1): "FAULT"}
    assert tuple(ack) in codes, f"no valid acknowledge code: {ack}"
    answer = codes[tuple(ack)]
    cyclePs = statistics.median(b["t"] - a["t"] for a, b in zip(cycles, cycles[1:]))
    mhz = fact("swd.clockMHz", round(1e6 / (period * cyclePs), 2))
    fact("swd.bitCycles", period)
    names = ["start", "AP", "RnW", "A2", "A3", "par", "stop", "park", "trn", "a0", "a1", "a2"]
    bits = [dio[r - 1] for r in bitRises]
    cutFalls = [next(f for f in reversed(falls) if f < r) for r in bitRises]
    cutFalls.append(bitRises[-1] + period // 2)             # SWCLK stays high after the last bit: close the span at the end of its high phase
    assert driven[bitRises[7]] == 1 and driven[bitRises[9]] == 0, "SWDIO is not driven for the request and released for the acknowledge"
    lo, hi = cutFalls[0] - 6, min(n, cutFalls[12] + 6)           # trim the idle cycles around the request
    cycles, clk, dio, driven = cycles[lo:hi], clk[lo:hi], dio[lo:hi], driven[lo:hi]
    shift = lambda xs: [x - lo for x in xs]
    bitRises, cutFalls = shift(bitRises), shift(cutFalls)
    n = len(cycles)
    segs = segments(cycles, text)
    d = Diagram(n, None, rulerEvery=period, rulerOrigin=cutFalls[0] % period)
    d.segments("instruction", segs)
    d.wave("SWCLK (pad 0)", clk)
    d.wave("SWDIO (pad 1)", dio)
    d.wave("host drives SWDIO", driven)
    d.spans("bit", [(cutFalls[j], cutFalls[j + 1], f"{names[j]}={bits[j]}") for j in range(12)])
    d.marks("target samples (SWCLK rise)", bitRises)
    d.vlines([cutFalls[0], cutFalls[8]])
    extra = fact("swd.primitiveGapCycles", cutFalls[8] - cutFalls[7] - period)
    return figure(d, "SWD request and acknowledge",
                  f"One SWD request, the read of DP register 0 (DPIDR), then the turnaround and the acknowledge, from the SWD test. The program sends the eight request bits "
                  f"with a WRITE primitive: <code>out pins, 1 side 0</code> puts the bit on SWDIO while it takes SWCLK low, and <code>nop side 1</code> raises SWCLK, which is when the target samples. "
                  f"A bit is {period} PIO cycles, so SWCLK is {mhz:g} MHz at this divider. Between the two primitives the program fetches the next command (<code>pull</code>, two <code>out</code>, <code>jmp</code>, <code>set pindirs</code>), which stretches the park bit by {extra} cycles. The second primitive, READ 4, releases SWDIO "
                  f"(the host-drives lane falls; the pull-up and the target take over) and samples four bits at the end of each low phase (<code>in pins, 1</code> just before the rise): "
                  f"the turnaround bit, then the three acknowledge bits, which are {ack[0]}{ack[1]}{ack[2]} here, read LSB first as <b>{answer}</b>.")


# ------------------------------------------------------------------------- JTAG and USB


def busBits(w, t, ident, width):
    """The pads of a bus just before time t, pad 0 first (x and z read as the pulled-up 1)."""
    value = w.at(ident, t).rjust(width, "0").replace("x", "1").replace("z", "1")
    return [int(value[width - 1 - i]) for i in range(width)]


JTAG_WALK = [1, 1, 0, 0, 0, 0, 0, 1, 1, 0]       # TMS of an instruction register scan of 4 bits from Run-Test/Idle: Select-DR, Select-IR,
                                                 # Capture-IR, Shift-IR (4 clocks, the last with TMS high), Update-IR, back to Run-Test/Idle
JTAG_STATES = ["Run-Test/Idle", "Select-DR", "Select-IR", "Capture-IR", "Shift-IR", "Shift-IR", "Shift-IR", "Shift-IR", "Exit1-IR", "Update-IR"]


def jtagTrace():
    def find(w, ident):
        times, _ = w.changes[ident]
        rises = []
        for t in times[1:]:
            before, after = busBits(w, t, ident, 4), busBits(w, t + 1, ident, 4)
            if before[0] == 0 and after[0] == 1:                    # TCK rises: TDI and TMS are what the target samples
                rises.append((t, before[2], before[1]))
        tms = [r[1] for r in rises]
        i = next(i for i in range(len(tms) - 9) if tms[i:i + 10] == JTAG_WALK and [r[2] for r in rises[i + 4:i + 8]] == [0, 1, 0, 0])
        return rises[i][0]
    return twoStageTrace(4, "Jtag", find, lead=2000, length=12000)


def jtagFigure(w):
    scope = "PioLoadCoreDut.core.slice0.block.engine"
    eng = Engine(w, scope, scope)
    ident = w.names["PioLoadCoreDut.bus"][0]
    cycles = eng.cycles(w.t0 - w.lead * 1000, w.t0 + (w.length - w.lead) * 1000, ticksOnly=True)
    tck, tdi, tms, tdo = zip(*[busBits(w, c["t"], ident, 4) for c in cycles])
    text = programLines("Jtag")
    rises = [k for k in range(1, len(cycles)) if tck[k] == 1 and tck[k - 1] == 0]
    falls = [k for k in range(1, len(cycles)) if tck[k] == 0 and tck[k - 1] == 1]
    first = next(i for i in range(len(rises) - 9) if [tms[r - 1] for r in rises[i:i + 10]] == JTAG_WALK)
    clockRises = rises[first:first + 10]
    gaps = {b - a for a, b in zip(clockRises, clockRises[1:])}
    assert len(gaps) == 1, f"the TCK period is not constant: {sorted(gaps)}"
    period = gaps.pop()
    sampled = [tdo[r - 1] for r in clockRises[4:8]]
    assert sampled == [1, 0, 0, 0], f"the Capture-IR value 0001 should shift out, LSB first: {sampled}"
    cutFalls = [next(f for f in reversed(falls) if f < r) for r in clockRises]
    cutFalls.append(clockRises[-1] + period // 2)
    cyclePs = statistics.median(b["t"] - a["t"] for a, b in zip(cycles, cycles[1:]))
    mhz = fact("jtag.clockMHz", round(1e6 / (period * cyclePs), 2))
    fact("jtag.bitCycles", period)
    sampleCycles = [k for k, c in enumerate(cycles) if c["tick"] and c["st"]["delayCnt"] == 0 and text[c["st"]["pc"]].startswith("in pins")]
    marksTdo = [k for k in sampleCycles if cutFalls[4] <= k < cutFalls[8]]
    assert len(marksTdo) == 4, "the host should sample TDO four times in Shift-IR"
    lo, hi = cutFalls[0] - 6, min(len(cycles), cutFalls[10] + 6)
    cycles, tck, tdi, tms, tdo = cycles[lo:hi], tck[lo:hi], tdi[lo:hi], tms[lo:hi], tdo[lo:hi]
    shift = lambda xs: [x - lo for x in xs]
    clockRises, cutFalls, marksTdo = shift(clockRises), shift(cutFalls), shift(marksTdo)
    n = len(cycles)
    d = Diagram(n, None, rulerEvery=period, rulerOrigin=cutFalls[0] % period)
    d.segments("instruction", segments(cycles, text))
    d.wave("TCK (pad 0)", tck)
    d.wave("TMS (pad 2)", tms)
    d.wave("TDI (pad 1)", tdi)
    d.wave("TDO (pad 3)", tdo)
    d.spans("TAP state", [(cutFalls[j], cutFalls[j + 1], JTAG_STATES[j]) for j in range(10)])
    d.spans("TDI bit", [(cutFalls[4 + j], cutFalls[5 + j], str([0, 1, 0, 0][j])) for j in range(4)])
    d.spans("TDO bit", [(cutFalls[4 + j], cutFalls[5 + j], str(sampled[j])) for j in range(4)])
    d.marks("target samples", clockRises)
    d.marks("host samples TDO", marksTdo)
    d.vlines([cutFalls[0], cutFalls[4], cutFalls[8]])
    return figure(d, "JTAG instruction register scan",
                  f"One instruction register scan of the JTAG test, IR &larr; 2 (USER), from Run-Test/Idle, with the TAP model as the target. "
                  f"The program is the one primitive of <code>Jtag.pio</code>: <code>out pins, 2 side 0</code> puts the clock's TDI and TMS on the pins while TCK goes low, "
                  f"<code>in pins, 1 side 1</code> reads TDO and raises TCK, which is when the target samples. A clock is {period} PIO cycles, so TCK is {mhz:g} MHz at this divider. "
                  f"The walk through the TAP is only TMS: 1, 1, 0, 0 from Run-Test/Idle to Shift-IR (Select-DR, Select-IR, Capture-IR), then the four bits with TMS high on the last, "
                  f"then 1, 0 through Update-IR back to Run-Test/Idle; the TAP state lane is the model's own. The bits of the value 2 go out on TDI, LSB first (0, 1, 0, 0), and the TDO samples "
                  f"are what Capture-IR loaded, 0001 shifted out LSB first: 1, 0, 0, 0. The host reads them as the value <b>1</b>, as the testbench expects.")


def usbBursts(w, dp, dm):
    """The packets on the bus of a trace: (time of the K that starts SYNC, symbols to the EOP, decoded packet or None)."""
    import PioUsb as U
    bitPs = USB_BIT / CLOCK_HZ * 1e12
    out, busy = [], 0
    times, values = w.changes[dp]
    for t, v in zip(times, values):
        if t < busy or v != "1" or w.at(dm, t + 1) != "0":
            continue
        symbols = []
        while len(symbols) < 400:
            ts = t + (len(symbols) + 0.5) * bitPs
            symbol = int(w.at(dp, ts)) | int(w.at(dm, ts)) << 1
            if symbol == U.SE0:
                break
            symbols.append(symbol)
        try:
            packet = U.decode(symbols + [U.SE0])
        except U.UsbError:
            packet = None
        out.append((t, len(symbols), packet))
        busy = t + (len(symbols) + 3) * bitPs
    return out


USB_PARAMS = ["-GN_PADS=3", "-GPULL_DOWN=3"]      # PioLoadCoreDut as the USB testbenches build it (Makefile, UsbBench.h)


def bitSignal(w, ident, fn):
    """A one-bit signal made from a vector signal: fn takes its value as an integer and gives 0 or 1. The result is a
    new key of w.changes, to use like an ident with w.at."""
    times, values = w.changes[ident]
    outTimes, outValues = [], []
    for t, v in zip(times, values):
        b = "x" if "x" in v.lower() or "z" in v.lower() else str(fn(int(v, 2)))
        if not outValues or outValues[-1] != b:
            outTimes.append(t)
            outValues.append(b)
    key = (ident, fn)
    w.changes[key] = (outTimes, outValues)
    return key


def usbLines(w, tb):
    """D+ (pad 1) and D- (pad 2) of the USB bus of a trace."""
    bus = w.names[f"{tb}.busValue"][0]
    return bitSignal(w, bus, lambda v: v >> 1 & 1), bitSignal(w, bus, lambda v: v >> 2 & 1)


def usbTrace():
    import PioUsb as U
    tb = "PioLoadCoreDut"
    sources = [sim / f"{tb}.sv", root / "Fpga" / "PioPads.sv"] + sorted(pio.glob("*.sv"))
    cpp = sim / "PioUsbTb.cpp"
    first = simulate("UsbBus", tb, sources, [(f"{tb}.busValue", 0)], cpp=cpp, params=USB_PARAMS)
    packets = usbBursts(first, *usbLines(first, tb))
    # the status stage of SET_ADDRESS: an IN token, answered at once with a zero-length DATA1 packet
    i = next(i for i in range(len(packets) - 1)
             if packets[i][2] and packets[i][2].pid == U.PID_IN and packets[i + 1][2] and packets[i + 1][2].pid == U.PID_DATA1
             and packets[i + 1][2].payload == bytes(2) and packets[i + 1][0] - packets[i][0] < 100e6)
    t0 = packets[i][0]
    lead, length = 11000, 71000
    engine = f"{tb}.core.slice0.block.engine"
    w = simulate("UsbWin", tb, sources, [(engine, 1), (engine + ".execute", 1), (tb, 1)], window=(t0 // 1000 - lead, length), cpp=cpp,
                 params=USB_PARAMS)
    w.t0, w.lead, w.length = t0, lead, length
    return w


def usbCycles(w):
    """The engine's cycles of the USB window with the bus: cached on the trace."""
    if hasattr(w, "usb"):
        return w.usb
    import PioUsb as U
    tb = "PioLoadCoreDut"
    eng = Engine(w, f"{tb}.core.slice0.block.engine", f"{tb}.core.slice0.block.engine")
    cycles = eng.cycles(w.t0 - w.lead * 1000, w.t0 + (w.length - w.lead) * 1000, ticksOnly=True)
    ids = dict(zip(("dpLine", "dmLine"), usbLines(w, tb)))
    ids["hostDriving"] = bitSignal(w, w.names[f"{tb}.hostOe"][0], lambda v: int(v & 6 != 0))
    ids["devOe"] = bitSignal(w, w.names[f"{tb}.devOe"][0], lambda v: int(v & 6 != 0))
    dp = [int(w.at(ids["dpLine"], c["t"])) for c in cycles]
    dm = [int(w.at(ids["dmLine"], c["t"])) for c in cycles]
    host = [int(w.at(ids["hostDriving"], c["t"])) for c in cycles]
    dev = [int(w.at(ids["devOe"], c["t"])) for c in cycles]
    symbol = [dp[k] | dm[k] << 1 for k in range(len(cycles))]
    n = len(cycles)
    ks = next(k for k in range(n) if dp[k] == 1 and dm[k] == 0)                       # the K that starts the host's SYNC
    packets = []
    k = ks
    while k < n:
        k = next((j for j in range(k, n) if dp[j] == 1 and dm[j] == 0), None)
        if k is None:
            break
        syms = []
        while True:
            idx = k + USB_BIT * len(syms) + USB_BIT // 2
            if idx >= n or symbol[idx] == U.SE0:
                break
            syms.append(symbol[idx])
        packets.append((k, syms))
        k = k + USB_BIT * (len(syms) + 3)
    assert len(packets) >= 2, "the window should hold the IN token and the answer"
    for (start, syms), want in zip(packets[:2], ("token", "data")):
        decoded = U.decode(syms + [U.SE0])
        assert U.encode(decoded)[:-3] == syms, f"the {want} packet on the bus is not what the codec makes of it"
        assert len(syms) == 32, f"the {want} packet should have 32 symbols (no bit stuffing)"
    w.usb = {"cycles": cycles, "dp": dp, "dm": dm, "host": host, "dev": dev, "symbol": symbol, "packets": packets,
             "decoded": [U.decode(p[1] + [U.SE0]) for p in packets[:2]], "text": programLines("UsbHost")}
    return w.usb


def usbPhases(cycles):
    names = ("fetch", "send", "release", "listen", "time-out", "receive")
    bounds = [lineIndex("UsbHost", p) for p in ("set pindirs, 3", "set pindirs, 0", "jmp pin sop", "mov isr, ~null", "nop [5]")]
    phase = lambda pc: names[sum(pc >= b for b in bounds)]
    out, start = [], 0
    for k in range(1, len(cycles) + 1):
        if k == len(cycles) or phase(cycles[k]["st"]["pc"]) != phase(cycles[start]["st"]["pc"]):
            out.append((start, k, phase(cycles[start]["st"]["pc"])))
            start = k
    return out


def usbDiagram(u, lo, hi, packets, label, phaseMin, extraMarks=()):
    """The lanes shared by the two USB figures for the samples lo..hi; `packets` = [(start sample, [(name, first bit, bits)], packet name)]."""
    cycles = u["cycles"][lo:hi]
    n = len(cycles)
    d = Diagram(n, None, rulerEvery=USB_BIT, rulerOrigin=(packets[0][0] - lo) % USB_BIT, labelEvery=4)
    phases = [(max(a, lo) - lo, min(b, hi) - lo, name if (min(b, hi) - max(a, lo)) >= phaseMin else "") for a, b, name in usbPhases(u["cycles"]) if b > lo and a < hi]
    d.spans("program is in", phases)
    d.wave("D+ (pad 1)", u["dp"][lo:hi])
    d.wave("D- (pad 2)", u["dm"][lo:hi])
    d.wave("host drives", u["host"][lo:hi])
    d.wave("device drives", u["dev"][lo:hi])
    names = {J: "J", K: "K", SE0: "SE0", SE1: "SE1"}
    d.bus("line symbol", u["symbol"][lo:hi], lambda v: names[v])
    return d, n


def usbTokenFigure(w):
    import PioUsb as U
    u = usbCycles(w)
    ks = u["packets"][0][0]
    token = u["decoded"][0]
    address, endpoint = U.tokenFields(token)
    firstDrive = next(k for k, v in enumerate(u["host"]) if v)
    lo, hi = max(0, firstDrive - 12), ks + 35 * USB_BIT + 12
    d, n = usbDiagram(u, lo, hi, [(ks, None, None)], "token", phaseMin=60)
    bits = U.bitsOf(bytes([U.pidByte(token.pid)]) + token.payload)
    fields = [("SYNC", 0, 8), (f"PID {U.PID_NAMES[token.pid]}", 8, 16), (f"ADDR {address}", 16, 23), (f"ENDP {endpoint}", 23, 27), ("CRC5", 27, 32), ("EOP", 32, 35)]
    symbols = u["packets"][0][1]
    raw = U.SYNC_BITS + bits
    assert U.nrzi(raw) == symbols, "the symbols are not the NRZI code of the token's bits"
    at = lambda j: ks - lo + j * USB_BIT
    d.spans("bit (NRZI decoded)", [(at(j), at(j + 1), str(raw[j])) for j in range(32)] + [(at(32), at(34), "SE0 SE0"), (at(34), at(35), "J")])
    d.spans("field", [(at(a), at(b), text) for text, a, b in fields])
    d.vlines([at(0), at(32)])
    idleJ = (ks - firstDrive) // USB_BIT
    fact("usb.idlePadSymbols", idleJ)
    fact("usb.bitCycles", USB_BIT)
    return figure(d, "USB low-speed IN token",
                  f"The host sends the IN token of the status stage of SET_ADDRESS (address {address}, endpoint {endpoint}) in the USB test; the device model is the one that answers in the next figure. "
                  f"The program <code>UsbHost.pio</code> takes one command word and three data words of 16 symbols each (48 symbols, bits 1:0 = D+ and D-). It sets both pins to outputs and sends every symbol with "
                  f"<code>out pins, 2 [{USB_BIT - 2}]</code>, which is {USB_BIT} PIO cycles, so one low-speed bit is {USB_BIT} cycles at {CLOCK_HZ // 1_000_000} MHz (1.5 Mbps). The first {idleJ} symbols are idle J, the padding, so that the packet ends on the end of the last word; "
                  f"then the K that starts SYNC, and SYNC is 0000 0001 in NRZI (every 0 toggles the line, a 1 keeps it: KJKJKJKK). The line symbols are the NRZI code of the bit lane: "
                  f"the PID byte {token.pid | (~token.pid & 0xF) << 4:#04x} (the PID and its complement), the 7-bit address, the 4-bit endpoint and the CRC5, all least significant bit first. "
                  f"The EOP is two SE0 symbols and a J. After the last word the program executes <code>set pindirs, 0</code> and releases the bus: the host's pull-downs and the device's pull-up on D- hold J.")


def usbAnswerFigure(w):
    import PioUsb as U
    u = usbCycles(w)
    ks, kd = u["packets"][0][0], u["packets"][1][0]
    answer = u["decoded"][1]
    text = u["text"]
    lo, hi = ks + 31 * USB_BIT, kd + 35 * USB_BIT + 12
    d, n = usbDiagram(u, lo, hi, [(kd, None, None)], "answer", phaseMin=30)
    cycles = u["cycles"]
    samples = [k for k in range(lo, hi) if cycles[k]["tick"] and cycles[k]["st"]["delayCnt"] == 0 and text[cycles[k]["st"]["pc"]].startswith("in pins")]
    firstSample = samples[0] - kd
    assert 0 <= firstSample < USB_BIT, "the first sample should be inside the first bit"
    sampled = [u["symbol"][k + 2] for k in samples[:32]]                   # the pins as the engine sees them: two cycles behind (input synchroniser)
    assert sampled == u["packets"][1][1][:len(sampled)], "the host samples what the device sent"
    pushes = [k for k in range(lo, hi) if cycles[k]["rxPush"]]
    wait = kd - (ks + 35 * USB_BIT)
    fact("usb.answerLatencyCycles", wait)
    fact("usb.firstSampleCycle", firstSample)
    bits = U.bitsOf(bytes([U.pidByte(answer.pid)]) + answer.payload)
    raw = U.SYNC_BITS + bits
    assert U.nrzi(raw) == u["packets"][1][1], "the symbols are not the NRZI code of the packet's bits"
    at = lambda j: kd - lo + j * USB_BIT
    d.spans("bit (NRZI decoded)", [(at(j), at(j + 1), str(raw[j])) for j in range(32)] + [(at(32), at(34), "SE0 SE0"), (at(34), at(35), "J")])
    d.spans("field", [(at(0), at(8), "SYNC"), (at(8), at(16), f"PID {U.PID_NAMES[answer.pid]}"), (at(16), at(32), "CRC16 of no data"), (at(32), at(35), "EOP")])
    d.marks("host samples", [k - lo for k in samples if k < hi])
    d.marks("word pushed", [k - lo for k in pushes])
    d.vlines([at(0), at(32)])
    return figure(d, "USB low-speed answer",
                  f"The device's answer to the IN token: a DATA1 packet with no data (the status stage of SET_ADDRESS), that is SYNC, the PID, and the CRC16 of nothing, which is 0000. The figure starts in the host's EOP. "
                  f"With the last word sent the program is in <code>listen</code>: <code>jmp pin sop</code> looks at D+ every other cycle (the time-out in X counts down, here 250 &micro;s). "
                  f"The device model starts {wait} PIO cycles ({wait / (CLOCK_HZ / 1e6):.1f} &micro;s) after the host's EOP ended. The first K of its SYNC takes the program to <code>sop</code>, a delay of five cycles that puts the first sample at cycle {firstSample} of that bit; "
                  f"from there <code>in pins, 2 [16]</code> samples the two pins every {USB_BIT} cycles, so a sample falls near the middle of every following bit (the marks), and "
                  f"after 16 symbols the autopush hands the first word to the RX FIFO. The program reads for as many words as the command said (eight here, so after the EOP it keeps sampling idle J); "
                  f"the Python side decodes the symbols that come back.")


figureList = {"UartTxTiming": (engineTrace, uartTxFigure), "UartRxTiming": (engineTrace, uartRxFigure),
              "TickDelayTiming": (engineTrace, tickFigure), "SyncTiming": (engineTrace, syncFigure),
              "StallTiming": (engineTrace, stallFigures),
              "SpiMode0Timing": (engineTrace, lambda w: spiFigure(w, 0)), "SpiMode1Timing": (engineTrace, lambda w: spiFigure(w, 1)),
              "I2cOverviewTiming": (i2cTrace, i2cOverviewFigure), "I2cBitTiming": (i2cTrace, i2cZoomFigure),
              "HostUartRxTiming": (hostRxTrace, hostRxFigure), "SessionTiming": (sessionTrace, sessionFigure),
              "Ps2SendTiming": (ps2Trace, ps2SendFigure), "SwdRequestTiming": (swdTrace, swdFigure),
              "JtagScanTiming": (jtagTrace, jtagFigure), "UsbTokenTiming": (usbTrace, usbTokenFigure), "UsbAnswerTiming": (usbTrace, usbAnswerFigure)}


def main():
    global checkOnly
    args = sys.argv[1:]
    checkOnly = "--check" in args
    wanted = [a for a in args if not a.startswith("--")]
    unknown = [name for name in wanted if name not in figureList]
    if unknown:
        sys.exit(f"no such figure: {', '.join(unknown)} (the figures: {', '.join(figureList)})")
    traces = {}
    for name, (trace, build) in figureList.items():
        if wanted and name not in wanted:
            continue
        if trace not in traces:
            traces[trace] = trace()
        writeFigure(name, build(traces[trace]))
    if checkOnly:
        factsText = json.dumps(facts, indent=1, sort_keys=True) + "\n"
        factsPath = outDir / "Facts.json"
        if not wanted and (not factsPath.is_file() or factsPath.read_text() != factsText):
            stale.append("Facts.json")
        if stale:
            sys.exit("stale timing figures (run `make timingFigures`): " + ", ".join(stale))
        print("timing figures are up to date")
    elif not wanted:
        (outDir / "Facts.json").write_text(json.dumps(facts, indent=1, sort_keys=True) + "\n")
        print("wrote docs/Site/Figures/Facts.json")


if __name__ == "__main__":
    main()
