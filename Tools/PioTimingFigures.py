#!/usr/bin/env python3
"""Generates the timing diagrams of the documentation website from the simulation.

  python3 Tools/PioTimingFigures.py [figure ...]     writes Site/Src/Figures/<Name>.html

The diagrams are not drawn by hand. The script runs the existing testbenches with a
waveform dump, reads the real signals of the engine, and turns them into SVG, so a diagram
shows what the RTL actually does. The text of each instruction comes from the `.pio` source.
The result is committed, so building the site needs neither the simulator nor this script.

Needs the generated Verilog of `make sim` and `make loaderSim` (Build/Sv, Build/*.v).
A page includes a figure with  <include src="Figures/UartTxTiming.html"></include>.
"""

import bisect
import re
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
buildDir = root / "Build"
outDir = root / "Site" / "Src" / "Figures"
workDir = buildDir / "Timing"
oss = Path.home() / "oss-cad-suite" / "environment"

# ------------------------------------------------------------------------- simulation


def shell(command):
    result = subprocess.run(["bash", "-c", f". {oss} >/dev/null 2>&1; {command}"], cwd=root,
                            capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"command failed: {command}\n{result.stdout}{result.stderr}")
    return result.stdout


def simulate(name, scopes, sources, window=None):
    """Compile `sources` with a dump module, run it, return the path of the VCD."""
    workDir.mkdir(parents=True, exist_ok=True)
    vcd = workDir / f"{name}.vcd"
    dump = workDir / f"{name}Dump.v"
    lines = [f'$dumpfile("{vcd}");']
    if window:                       # (start, length) in nanoseconds: dump only that part of the run
        lines.append(f"#{window[0]}")
    lines += [f"$dumpvars({depth}, {scope});" for scope, depth in scopes]
    if window:
        lines.append(f"#{window[1]} $dumpoff;")
    dump.write_text("module TraceDump;\n  initial begin\n    " + "\n    ".join(lines) + "\n  end\nendmodule\n")
    vvp = workDir / f"{name}.vvp"
    files = " ".join(str(s) for s in sources)
    shell(f"iverilog -g2005 -Wno-timescale -o {vvp} {buildDir}/Sv/Timescale.v {files} {dump}")
    shell(f"vvp -n {vvp}")
    return vcd


# ------------------------------------------------------------------------- waveform reader


class Waves:
    """The value changes of a VCD, looked up by hierarchical name."""

    def __init__(self, path):
        self.names = {}        # full name -> (id, width)
        self.changes = {}      # id -> ([times], [values])
        scope = []
        ids = {}
        with open(path) as f:
            for line in f:
                if line.startswith("$scope"):
                    scope.append(line.split()[2])
                elif line.startswith("$upscope"):
                    scope.pop()
                elif line.startswith("$var"):
                    parts = line.split()
                    self.names[".".join(scope + [parts[4]])] = (parts[3], int(parts[2]))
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


# state vector of one engine: Fpga/Interfaces/PioStatePkg.sv, most significant field first
stateFields = [("pc", 5), ("x", 32), ("y", 32), ("osr", 32), ("isr", 32), ("osrCount", 6), ("isrCount", 6),
               ("delayCnt", 5), ("execValid", 1), ("execInstr", 16), ("irqWaitActive", 1)]


def unpack(value, width=168):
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
                    "txEmpty": sig("txEmpty"), "txPop": sig("txPop"), "rxPush": sig("rxPush"),
                    "pinsSync": sig("pinsSync")}
        for key, (s, n) in (extra or {}).items():
            self.ids[key] = waves.find(s, n)
        clk = waves.edges(self.ids["clk"], "1")
        self.edgesPs = clk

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

    def __init__(self, samples, cellWidth=None, unit="PIO cycle", rulerEvery=8, rulerOrigin=0):
        # without a cell width the diagram is about 1000 units wide, which is close to the page width
        cellWidth = cellWidth or (1000 - self.labelWidth - 12) / samples
        self.n, self.cw, self.unit = samples, cellWidth, unit
        self.rulerEvery, self.rulerOrigin = rulerEvery, rulerOrigin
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
                if k < self.n:
                    head.append(f'<text class="dSub" x="{self.x(k) + 2:g}" y="14">{k - self.rulerOrigin}</text>')
        for k in self.grid:
            head.append(f'<line class="dCut" x1="{self.x(k):g}" y1="22" x2="{self.x(k):g}" y2="{height - 6}"/>')
        head.append(f'<text class="dSub" x="6" y="14">{esc(self.unit)} number</text>')
        return (f'<svg viewBox="0 0 {width:g} {height:g}" style="max-width:{width:g}px" role="img" aria-label="{esc(label)}">\n'
                + "\n".join(head + self.parts) + "\n</svg>")


def figure(diagram, label, caption):
    return f'<figure class="diagram timing">\n{diagram.svg(label)}\n<figcaption>{caption}</figcaption>\n</figure>\n'


def writeFigure(name, html):
    outDir.mkdir(parents=True, exist_ok=True)
    (outDir / f"{name}.html").write_text(html)
    print(f"wrote Site/Src/Figures/{name}.html")


# ------------------------------------------------------------------------- the traces


def engineTrace():
    sv = buildDir / "Sv"
    sources = [sv / "Sim" / "PioEngineTb.v"] + sorted((sv / "Sim").glob("Pio*Test.v")) + sorted((sv / "Sim").glob("*Model.v"))
    sources += sorted((sv / "Pio").glob("*.v"))
    sources += [buildDir / f"{n}.v" for n in ("TestIsaA", "TestIsaB", "TestAuto", "SpiCpha0", "SpiCpha1", "UartTx", "UartRx")]
    vcd = simulate("EngineTb", [("PioEngineTb.uart", 0), ("PioEngineTb.spi", 0), ("PioEngineTb.stall", 0)], sources)
    return Waves(vcd)


def uartLine(w, pair, t):
    """The UART line of one pair in PioUartLoopTest (bit `pair` of lineW)."""
    value = w.at(w.find("PioEngineTb.uart", "lineW"), t)
    return int(value.rjust(2, "0")[-1 - pair])


def uartTxFigure(w):
    scope = "PioEngineTb.uart.pair[0].tx"
    eng = Engine(w, scope, "PioEngineTb.uart")
    pops = w.edges(w.find(scope, "txPop"), "1")
    pop = pops[0]
    cycles = eng.cycles(pop - 5 * 10000, pop + 100 * 10000, ticksOnly=True)
    first = next(k for k, c in enumerate(cycles) if c["txPop"])
    line = [uartLine(w, 0, c["t"]) for c in cycles]
    startEdge = next(k for k, v in enumerate(line) if k > first and v == 0)
    origin = max(0, first - 4)
    n = startEdge + 80 + 8 - origin
    cycles, line = cycles[origin:origin + n], line[origin:origin + n]
    first, startEdge = first - origin, startEdge - origin
    text = programLines("UartTx")
    d = Diagram(n, None, rulerEvery=8, rulerOrigin=startEdge)
    d.segments("instruction", segments(cycles, text))
    d.wave("tx pin", line)
    d.bus("x", [c["st"]["x"] for c in cycles], lambda v: str(v - (1 << 32) if v >= 1 << 31 else v))
    d.wave("TX FIFO empty", [1 if c["txEmpty"] else 0 for c in cycles])
    bitsText = []
    for i in range(8):
        a = startEdge + 8 * (i + 1)
        values = set(line[a:a + 8])
        assert len(values) == 1, f"bit {i} is not constant: {line[a:a + 8]}"
        bitsText.append((a, a + 8, f"D{i}={line[a]}"))
    d.spans("frame", [(startEdge, startEdge + 8, "start")] + bitsText + [(startEdge + 72, startEdge + 80, "stop")])
    d.vlines([startEdge, startEdge + 80])
    return figure(d, "UartTx timing", "One byte sent by <code>UartTx.pio</code> (engine at divider 1, so a PIO cycle is a clock). "
                  "Cycle 0 is the first cycle of the start bit. The <code>pull</code> that takes the byte from the FIFO executes two cycles earlier, and "
                  "the line falls one cell after <code>set pins, 0</code>, because a pin changes at the <em>end</em> of the cycle in which "
                  "its instruction executes. Dashed boxes are cycles in which <code>pull</code> stalled on an empty FIFO. The byte is 0x48; "
                  "the 7 cycles of delay on <code>out</code> plus the cycle of <code>jmp</code> make 8 cycles per bit.")


def firstFall(cycles, line, after=0):
    return next(k for k in range(max(after, 1), len(cycles)) if line[k - 1] == 1 and line[k] == 0)


def uartRxFigure(w):
    scope = "PioEngineTb.uart.pair[0].rx"
    eng = Engine(w, scope, "PioEngineTb.uart")
    cycles = eng.cycles(0, 10**12, ticksOnly=True)
    line = [uartLine(w, 0, c["t"]) for c in cycles]
    # the first frame that the receiver sees
    fall = firstFall(cycles, line, 1)
    lead = min(6, fall)
    origin, n = fall - lead, lead + 80 + 14
    cycles, line = cycles[origin:origin + n], line[origin:origin + n]
    fall = lead
    text = programLines("UartRx")
    segs = segments(cycles, text)
    sync = [int(c["pinsSync"][-1]) for c in cycles]
    sampled = [s[0] for s in segs if text[s[2]].startswith("in ") and not s[3]]
    pushes = [k for k, c in enumerate(cycles) if c["rxPush"]]
    d = Diagram(n, None, rulerEvery=8, rulerOrigin=fall)
    d.segments("instruction", segs)
    d.wave("rx pin", line)
    d.wave("after 2 flops", sync)
    d.bus("x", [c["st"]["x"] for c in cycles], lambda v: str(v - (1 << 32) if v >= 1 << 31 else v))
    d.bus("ISR [31:24]", [c["st"]["isr"] >> 24 for c in cycles], lambda v: f"{v:02X}")
    d.marks("sample (in pins)", sampled)
    d.marks("push to RX FIFO", pushes)
    cells = [(fall, fall + 8, "start")] + [(fall + 8 * (i + 1), fall + 8 * (i + 2), f"D{i}={line[fall + 8 * (i + 1)]}") for i in range(8)] + [(fall + 72, fall + 80, "stop")]
    d.spans("frame", cells)
    d.vlines([fall, fall + 80])
    return figure(d, "UartRx timing", "<code>UartRx.pio</code> receiving the byte sent above, with the engine at divider 1. The line falls in cycle 0. The synchroniser delays it by two clocks, "
                  "so <code>wait 0 pin 0</code> completes in cycle 2; <code>set x, 7 [10]</code> takes the next 11 cycles and the first <code>in pins, 1</code> runs in cycle 14, "
                  "twelve cycles after the engine saw the edge (a bit and a half). After that each bit is 8 cycles, so the samples (green) are 8 cycles apart. "
                  "The program is written as if the engine saw the edge at once, which would put the samples in the middle of the bits. At divider 1 the two flops cost two <em>whole</em> PIO cycles, "
                  "so the samples land 6 cycles into each 8-cycle bit. At a real baud divider (29 clocks per PIO cycle) the same two clocks are less than a tenth of a cycle. "
                  "The byte appears in ISR bits 31:24 and is pushed after the stop bit has been checked (<code>jmp pin goodStop</code>).")


def tickFigure(w):
    scope = "PioEngineTb.uart.pair[1].tx"
    eng = Engine(w, scope, "PioEngineTb.uart")
    pop = w.edges(w.find(scope, "txPop"), "1")[0]
    cycles = eng.cycles(pop - 6 * 10000, pop + 330 * 10000, ticksOnly=False)
    line = [uartLine(w, 1, c["t"]) for c in cycles]
    first = next(k for k, c in enumerate(cycles) if c["txPop"])
    text = programLines("UartTx")
    d = Diagram(len(cycles), None, unit="clock", rulerEvery=30, rulerOrigin=first)
    d.segments("instruction", segments(cycles, text))
    d.wave("tick", [1 if c["tick"] else 0 for c in cycles])
    d.bus("delayCnt", [c["st"]["delayCnt"] for c in cycles])
    d.wave("tx pin", line)
    ticks = [k for k, c in enumerate(cycles) if c["tick"] and k >= first]
    d.spans("PIO cycles", [(a, b, str(b - a)) for a, b in zip(ticks, ticks[1:])][:9])
    return figure(d, "Ticks and delays", "The same engine at the real UART divider, 29 + 76/256, drawn per clock. The engine does something only on a <em>tick</em>; between ticks "
                  "nothing changes. The ticks are 29 or 30 clocks apart, and 76 in every 256 gaps are the long ones. An instruction with a delay, such as <code>set pins, 0 [6]</code>, "
                  "issues on one tick and then waits while <code>delayCnt</code> counts 6, 5, &#8230; 0, one step per tick. Cycle 0 is the <code>pull</code>.")


def spiFigure(w, mode):
    scope, spi = "PioEngineTb.spi.block.engine", "PioEngineTb.spi"
    eng = Engine(w, scope, spi)
    ids = {k: w.find(spi, k) for k in ("sck", "mosi", "miso", "csN")}
    cycles = eng.cycles(0, 10**12, ticksOnly=True)
    sck = [int(w.at(ids["sck"], c["t"])) for c in cycles]
    csn = [w.at(ids["csN"], c["t"]).rjust(2, "0") for c in cycles]
    select = "10" if mode == 0 else "01"        # chip select of the divider-4 run that uses this mode
    rises = [k for k in range(1, len(cycles)) if sck[k - 1] == 0 and sck[k] == 1 and csn[k] == select]
    lead = min(6, rises[0] - (2 if mode == 0 else 0))
    origin = rises[0] - (2 if mode == 0 else 0) - lead
    n = lead + 8 * 4 + 6
    cycles, sck = cycles[origin:origin + n], sck[origin:origin + n]
    mosi = [int(w.at(ids["mosi"], c["t"])) for c in cycles]
    miso = [int(w.at(ids["miso"], c["t"])) for c in cycles]
    text = programLines("SpiCpha0" if mode == 0 else "SpiCpha1")
    segs = segments(cycles, text)
    writes = [s[0] for s in segs if text[s[2]].split(" ")[0] in ("out", "mov") and "x," not in text[s[2]] and not s[3]]
    reads = [s[0] for s in segs if text[s[2]].startswith("in ") and not s[3]]
    d = Diagram(n, 20, rulerEvery=4, rulerOrigin=lead)
    d.segments("instruction", segs)
    d.wave("SCK", sck)
    d.wave("MOSI", mosi)
    d.wave("MISO", miso)
    d.marks("MOSI written" if mode == 0 else "MOSI written (mov)", writes)
    d.marks("MISO read (in)", reads)
    cells = []
    for i in range(8):
        a = lead + 4 * i
        values = set(mosi[a:a + 4])
        assert len(values) == 1, f"mode {mode} bit {i} not constant: {mosi[a:a + 4]}"
        cells.append((a, a + 4, f"D{7 - i}={mosi[a]}"))
    d.spans("MOSI bit", cells)
    d.vlines([lead, lead + 32])
    if mode == 0:
        caption = ("<code>SpiCpha0.pio</code> at divider 4, so each PIO cycle is four clocks and each bit takes four PIO cycles (two low, two high). "
                   "<code>out pins, 1 side 0 [1]</code> puts the next MOSI bit on the pin <em>while SCK goes low</em>; two cycles later "
                   "<code>in pins, 1 side 1 [1]</code> raises SCK and reads MISO. The slave samples MOSI on the rising edge, which is two cycles after the bit appeared, "
                   "so the bit is stable when it is sampled. The data is 0xA5.")
    else:
        caption = ("<code>SpiCpha1.pio</code> at divider 4. <code>out x, 1 side 0</code> takes the next bit from the OSR (this is where an empty FIFO stalls, with SCK low). "
                   "<code>mov pins, x side 1 [1]</code> then raises SCK and presents the bit in the same cycle, so data changes on the rising edge, "
                   "and <code>in pins, 1 side 0</code> lowers SCK and reads MISO. The slave samples MOSI on the falling edge, half a bit after it appeared. The data is 0x12.")
    return figure(d, f"SPI mode {mode} timing", caption)


def hostRxTrace():
    sv = buildDir / "Sv"
    sources = [sv / "Sim" / "HostUartRxTb.v"] + sorted((sv / "Pio").glob("*.v"))
    return Waves(simulate("HostRx", [("HostUartRxTb", 1), ("HostUartRxTb.dut", 1)], sources))


def i2cTrace():
    sv = buildDir / "Sv"
    sources = [sv / "Sim" / "PioI2cTb.v", sv / "Sim" / "I2cSlaveModel.v"] + sorted((sv / "Pio").glob("*.v"))
    # the first transaction of PioI2cTb (write 0x50 [10 AB CD]) starts at about 9.711 ms
    vcd = simulate("I2cWin", [("PioI2cTb.core.block.engine", 1), ("PioI2cTb.core.block.engine.execute", 1), ("PioI2cTb.bus", 0)], sources, window=(9690000, 90000))
    return Waves(vcd)


def i2cBus(w, t, ident):
    value = w.at(ident, t).rjust(2, "0").replace("x", "1").replace("z", "1")
    return int(value[0]), int(value[1])        # SCL, SDA


def i2cData(w):
    scope = "PioI2cTb.core.block.engine"
    eng = Engine(w, scope, scope)
    ident = w.names["PioI2cTb.bus"][0]
    cycles = eng.cycles(9690000 * 1000, 9780000 * 1000, ticksOnly=True)
    scl, sda = zip(*[i2cBus(w, c["t"], ident) for c in cycles])
    start = next(k for k in range(1, len(cycles)) if scl[k] == 1 and sda[k - 1] == 1 and sda[k] == 0)
    rises = [k for k in range(start, len(cycles)) if scl[k] == 1 and scl[k - 1] == 0]
    falls = [k for k in range(start, len(cycles)) if scl[k] == 0 and scl[k - 1] == 1]
    return eng, cycles, list(scl), list(sda), start, rises, falls


def i2cOverviewFigure(w):
    eng, cycles, scl, sda, start, rises, falls = i2cData(w)
    lead, bitsShown = 8, 18
    origin = start - lead
    n = lead + (falls[bitsShown] - start) + 14
    c, s1, s2 = cycles[origin:origin + n], scl[origin:origin + n], sda[origin:origin + n]
    rel = lambda k: k - origin
    d = Diagram(n, None, rulerEvery=32, rulerOrigin=rel(start))
    d.wave("SCL", s1)
    d.wave("SDA", s2)
    cells, bytesShown, bound = [], [], [rel(start)]
    for j in range(bitsShown):
        a = bound[-1]
        b = rel(falls[j + 1]) + 1
        bound.append(b)
        value = s2[rel(rises[j])]
        label = (("ACK" if value == 0 else "NAK") if j % 9 == 8 else str(value))
        cells.append((a, b, label))
    for byte in range(bitsShown // 9):
        value = 0
        for j in range(8):
            value = value * 2 + s2[rel(rises[byte * 9 + j])]
        text = f"address 0x{value >> 1:02X}, {'read' if value & 1 else 'write'} (0x{value:02X})" if byte == 0 else f"data 0x{value:02X}"
        bytesShown.append((bound[byte * 9], bound[byte * 9 + 9], text))
    d.spans("bit", [(rel(start), rel(start) + 1, "")] + cells)
    d.spans("byte", bytesShown)
    d.marks("START", [rel(start)])
    d.vlines([rel(start)])
    return figure(d, "I2C write transaction", "The first transaction of the I2C test: the master writes the register pointer 0x10 to the device at address 0x50 "
                  "(<code>Tools/PioI2c.py write 50 10ABCD</code>; the same program produces every byte). A START is SDA falling while SCL is high. Each byte is eight bits, "
                  "most significant first, plus a ninth ACK slot in which the slave pulls SDA low. SDA only changes while SCL is low. Every bit is 32 PIO cycles, "
                  "which is what the delays in <code>I2c.pio</code> add up to.")


def i2cZoomFigure(w):
    eng, cycles, scl, sda, start, rises, falls = i2cData(w)
    text = programLines("I2c")
    # start at the `out pindirs, 1` that begins the third bit of the first byte
    issues = [s for s in segments(cycles, text) if s[2] == 4 and s[0] > falls[2]]
    first = issues[0][0]
    n = 64 + 4
    c = cycles[first:first + n]
    s1, s2 = scl[first:first + n], sda[first:first + n]
    sync = [int(x["pinsSync"].rjust(2, "0")[-2]) for x in c]       # SCL (pin 1) after the two flops
    segs = segments(c, text)
    reads = [s[0] for s in segs if text[s[2]].startswith("in ")]
    d = Diagram(n, 13, rulerEvery=8, rulerOrigin=0)
    d.segments("instruction", segs)
    d.wave("SCL", s1)
    d.wave("SCL after 2 flops", sync)
    d.wave("SDA", s2)
    d.marks("SDA read (in)", reads)
    d.spans("bit", [(0, 32, f"bit with SDA = {s2[16]}"), (32, 64, f"bit with SDA = {s2[48]}")])
    d.vlines([0, 32, 64])
    return figure(d, "One I2C bit", "Two bits of the address byte at cycle resolution. One bit is five instructions that add up to 32 cycles: "
                  "<code>out pindirs, 1 [7]</code> (8 cycles) sets SDA, <code>nop side 1 [2]</code> (3) raises SCL, <code>wait 1 pin, 1 [4]</code> (5) waits until SCL "
                  "really is high, which is what lets a slave stretch the clock, <code>in pins, 1 [7]</code> (8) reads SDA in the middle of the SCL pulse, and "
                  "<code>jmp x-- bitloop side 0 [7]</code> (8) lowers SCL. SDA changes while SCL is low, and the clock the engine sees is two clocks late because of the synchroniser, which at this divider is one PIO cycle.")


def stallFigures(w):
    scope = "PioEngineTb.stall.eng"
    eng = Engine(w, scope, "PioEngineTb.stall", extra={"rxFull": (scope, "rxFull"), "rxLevel": (scope + ".execute", "rxLevel")})
    cycles = eng.cycles(0, 10**12, ticksOnly=True)
    text = ["in pins, 8", "jmp 0"]
    stalls = [k for k, c in enumerate(cycles) if c["stall"]]
    k0 = stalls[0]
    release = next(k for k, c in enumerate(cycles) if c["rxPush"] and k > k0 + 100)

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
    return (figure(first, "Autopush filling the RX FIFO", "The test program is <code>in pins, 8</code> and <code>jmp 0</code> with autopush at 16 bits and the pins held at 0xA5, so every word pushed is 0x0000A5A5. "
                   "Every second <code>IN</code> completes a 16-bit word and pushes it. Nobody reads the RX FIFO, so after four pushes it is full (level 4) and the next <code>IN</code> "
                   "that would push <em>stalls</em> (dashed). Look at the ISR: it stays at 0x000000A5 and <code>isrCount</code> stays at 8. The stalled <code>IN</code> shifts nothing.")
            + figure(second, "Autopush released", "About 270 cycles later (cycle 0 here is 8 cycles before the release) the CPU pops one word. "
                     "The level drops to 3, the stalled <code>IN</code> is retried and now shifts once and pushes: the word is 0x0000A5A5 and the ISR is cleared. "
                     "An engine that shifted on every stalled cycle would have pushed 0xA5A5A5A5; <code>PioAutopushStallTest</code> checks for that."))


def syncFigure(w):
    scope = "PioEngineTb.uart.pair[0].rx"
    eng = Engine(w, scope, "PioEngineTb.uart")
    cycles = eng.cycles(0, 10**12, ticksOnly=True)
    line = [uartLine(w, 0, c["t"]) for c in cycles]
    fall = firstFall(cycles, line, 1)
    lead = min(3, fall)
    c, line = cycles[fall - lead:fall - lead + 14], line[fall - lead:fall - lead + 14]
    text = programLines("UartRx")
    d = Diagram(len(c), 44, unit="clock", rulerEvery=1, rulerOrigin=lead)
    d.segments("instruction", segments(c, text))
    d.wave("rx pin", line)
    d.wave("after 2 flops", [int(x["pinsSync"][-1]) for x in c])
    return figure(d, "Input synchroniser", "The start bit of a UART frame reaches <code>wait 0 pin 0</code>. The pin goes through two flip-flops, so the engine sees the falling edge two clocks "
                  "after it happened. The <code>wait</code> is stalled (dashed) until then and completes in the first clock in which the synchronised pin is low. "
                  "Here the divider is 1, so a clock is a PIO cycle and the delay is two PIO cycles.")


def hostRxFigure(w):
    scope = "HostUartRxTb.dut"
    clk = w.find("HostUartRxTb", "clk")
    ids = {k: w.find(scope, k) for k in ("state", "cnt", "rxSync", "bitIdx")}
    rx = w.find("HostUartRxTb", "rx")
    got = w.find("HostUartRxTb", "gotCount")
    edges = w.edges(clk, "1")
    fallsRx = [t for t, v in zip(*w.changes[rx]) if v == "0"]
    start = fallsRx[0] + int(20 * 8680.5556 * 1000)          # third frame of the first test: 0x55
    first = next(k for k, t in enumerate(edges) if t >= start) - 4
    n = 4 + 10 * 234 + 40
    samples = edges[first:first + n]
    names = {0: "IDLE", 1: "START", 2: "DATA", 3: "STOP", 4: "WAIT_HIGH"}
    state = [int(w.at(ids["state"], t), 2) for t in samples]
    line = [int(w.at(rx, t)) for t in samples]
    sync = [int(w.at(ids["rxSync"], t)) for t in samples]
    cnt = [int(w.at(ids["cnt"], t), 2) for t in samples]
    count = [int(w.at(got, t), 2) for t in samples]
    shifts = [k for k in range(n) if state[k] == 2 and cnt[k] == 0]
    done = [k for k in range(1, n) if count[k] != count[k - 1]]
    edge = next(k for k in range(1, n) if line[k - 1] == 1 and line[k] == 0)
    d = Diagram(n, None, unit="clock", rulerEvery=234, rulerOrigin=edge)
    d.wave("rx pin", line)
    d.wave("after 2 flops", sync)
    d.bus("state", state, lambda v: names.get(v, "?"))
    d.marks("sample", shifts)
    d.marks("byte out", done)
    cells = [(edge, edge + 234, "start")] + [(edge + 234 * (i + 1), edge + 234 * (i + 2), f"D{i}") for i in range(8)] + [(edge + 2106, edge + 2340, "stop")]
    d.spans("frame", cells)
    d.vlines([edge, edge + 2340])
    return figure(d, "HostUartRx timing", "<code>HostUartRx</code> receiving 0x55 at 27 MHz and 115200 baud: 234 clocks per bit. The falling edge reaches <code>ST_IDLE</code> through two flops, "
                  "<code>ST_START</code> waits half a bit and checks that the line is still low (the glitch filter), and then <code>ST_DATA</code> samples every 234 clocks, "
                  "which puts each sample near the middle of its bit. <code>ST_STOP</code> checks the stop bit and the byte leaves one clock later. The marks are drawn on the clock in which the sample is taken.")


def decodeUart(w, name, window):
    ident = w.names["PioI2cTb." + name][0]
    bit = 1e12 / 115200
    out, last = [], -1
    for t, v in zip(*w.changes[ident]):
        if v != "0" or t < last or not (window[0] <= t <= window[1]):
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
        size = {0x01: 4 + 26 + 2 * count + 1, 0x02: 4 + 4 * count + 1, 0x81: 6, 0x82: 4 + 4 * count + 1}.get(kind)
        if size is None or i + size > len(bytesList):
            break
        label = {0x01: f"load frame, {count} words", 0x02: f"data frame, {count} words", 0x81: "ack", 0x82: f"RX data, {count} words"}[kind]
        if kind == 0x81:
            label = f"ack {bytesList[i + 4][1]}"
        out.append((t0, bytesList[i + size - 1][0] + int(10 * bit), label))
        i += size
    return out


def sessionTrace():
    sv = buildDir / "Sv"
    sources = [sv / "Sim" / "PioI2cTb.v", sv / "Sim" / "I2cSlaveModel.v"] + sorted((sv / "Pio").glob("*.v"))
    return Waves(simulate("I2cUart", [("PioI2cTb.uartRx", 0), ("PioI2cTb.uartTx", 0), ("PioI2cTb.bus", 0)], sources))


def sessionFigure(w):
    lo, hi, step = 5.8e9, 13.5e9, 2.5e7                       # ps: a window of the I2C test, 25 us per sample
    n = int((hi - lo) / step)
    hostFrames = frames(decodeUart(w, "uartRx", (0, 14e9)))
    fpgaFrames = frames(decodeUart(w, "uartTx", (0, 14e9)))
    cell = lambda t: int((t - lo) / step)

    def lane(items):
        return [(cell(a), max(1, cell(b) - cell(a)), 0, False, label) for a, b, label in items if lo <= a < hi]
    bus = w.names["PioI2cTb.bus"][0]
    times = w.changes[bus][0]
    busy = [0] * n
    for t in times:
        if lo <= t < hi:
            busy[cell(t)] = 1
    d = Diagram(n, None, unit="cell of 25 \u00b5s", rulerEvery=40, rulerOrigin=0)
    d.segments("host to FPGA", lane(hostFrames))
    d.segments("FPGA to host", lane(fpgaFrames))
    d.wave("I2C bus active", busy)
    return figure(d, "A session on the wire", "A stretch of the I2C test on the two UART wires of the host link (time runs left to right, one cell is 25 &micro;s, a byte takes 87 &micro;s). The host sends a data frame; "
                  "the FPGA acknowledges it when the frame has arrived <em>and its checksum is good</em>, and the I2C transaction starts at once. The words that the engine pushes while the transaction runs "
                  "come back as <em>RX data</em>. The next data frame (host to FPGA) and the RX data (FPGA to host) overlap, because the two wires are independent, "
                  "but the acknowledgement of the first frame is always sent first.")


def hdmiFigure(_unused):
    src = (root / "Fpga" / "Hdmi" / "VideoTiming.sv").read_text()
    consts = {k: int(v) for k, v in re.findall(r"(\w+)\s*=\s*(\d+)", src.split("localparam", 1)[1].split(";")[0] + ";" + src.split("localparam", 2)[2].split(";")[0] + ";")}
    ha, hf, hs, ht = (consts[k] for k in ("H_ACTIVE", "H_FRONT", "H_SYNC", "H_TOTAL"))
    va, vf, vs, vt = (consts[k] for k in ("V_ACTIVE", "V_FRONT", "V_SYNC", "V_TOTAL"))
    hb = ht - ha - hf - hs
    vb = vt - va - vf - vs
    h = Diagram(ht, 1.1, unit="pixel clock", rulerEvery=100, rulerOrigin=0)
    h.wave("de", [1 if k < ha else 0 for k in range(ht)])
    h.wave("hSync", [0 if ha + hf <= k < ha + hf + hs else 1 for k in range(ht)])
    h.spans("one line", [(0, ha, f"active {ha}"), (ha, ha + hf, f"{hf}"), (ha + hf, ha + hf + hs, f"sync {hs}"), (ha + hf + hs, ht, f"back {hb}")])
    v = Diagram(vt, 1.7, unit="line", rulerEvery=50, rulerOrigin=0)
    v.wave("de (rows)", [1 if k < va else 0 for k in range(vt)])
    v.wave("vSync", [0 if va + vf <= k < va + vf + vs else 1 for k in range(vt)])
    v.spans("one frame", [(0, va, f"active {va}"), (va, va + vf, ""), (va + vf, va + vf + vs, ""), (va + vf + vs, vt, f"back {vb}")])
    return (figure(h, "Horizontal video timing", f"One video line of <code>VideoTiming</code>: {ha} active pixels, a front porch of {hf}, a sync pulse of {hs} (active low) and a back porch of {hb}, "
                   f"{ht} pixel clocks in all. <code>de</code> is the data enable that tells the encoder a pixel is valid. The numbers are read from the constants in the source.")
            + figure(v, "Vertical video timing", f"One frame: {va} active lines, a front porch of {vf} lines, vertical sync for {vs} lines (active low) and a back porch of {vb}, {vt} lines in all. "
                     f"At 25.2 MHz that is {ht} &times; {vt} = {ht * vt} clocks per frame, about 60 frames per second."))


def main():
    wanted = sys.argv[1:]
    figures = {"StallTiming": (engineTrace, stallFigures), "SyncTiming": (engineTrace, syncFigure),
               "HostUartRxTiming": (hostRxTrace, hostRxFigure), "SessionTiming": (sessionTrace, sessionFigure),
               "HdmiTiming": (lambda: None, hdmiFigure),"UartTxTiming": (engineTrace, uartTxFigure), "UartRxTiming": (engineTrace, uartRxFigure),
               "TickDelayTiming": (engineTrace, tickFigure),
               "I2cOverviewTiming": (i2cTrace, i2cOverviewFigure), "I2cBitTiming": (i2cTrace, i2cZoomFigure),
               "SpiMode0Timing": (engineTrace, lambda w: spiFigure(w, 0)), "SpiMode1Timing": (engineTrace, lambda w: spiFigure(w, 1))}
    traces = {}
    for name, (trace, build) in figures.items():
        if wanted and name not in wanted:
            continue
        if trace not in traces:
            traces[trace] = trace()
        writeFigure(name, build(traces[trace]))


if __name__ == "__main__":
    main()
