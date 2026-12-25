#!/usr/bin/env python3
"""X census of a gate-level run: which flip-flop outputs never take a known value (0 or 1), and which are X at the end of the run.

A flip-flop with no reset whose next-state logic reads itself (a counter, a pointer) stays X for ever in a 4-state gate-level
simulation, however the cocotb tests drive the chip (the `core.responder.idx` case, fixed in e28b103). Every flop that is
never known in a whole run is listed here, so this finds that class on the netlist the flow produced, without a list of suspects.
What it lists must be read: storage that is written before it is read (FIFO words, data paths) is fine; counters, pointers,
state and flags are not.

Run, from test/ (the routed netlist in test/gate_level_netlist.v, the waveform tb.fst that the gate-level tests write):
    GATES=yes PDK_ROOT=$HOME/.ciel make              # the four tests, about 90 s
    fst2vcd tb.fst > Build/Tb.vcd                    # oss-cad-suite; the file is about 700 MB
    python3 -I Tools/GateLevelXCensus.py test/gate_level_netlist.v Build/Tb.vcd

The flip-flops are the cells of the netlist whose type contains 'df'; each Q pin is found in the waveform as tb.<top>.<instance>.Q
(the testbench dumps every cell as a scope). About 45 s for 2,994 flops over 1.5 ms of simulated time.
"""
import collections
import re
import sys
from pathlib import Path

if len(sys.argv) != 3:
    sys.exit("usage: GateLevelXCensus.py gate_level_netlist.v tb.vcd")
netlist, vcdPath = sys.argv[1], sys.argv[2]
text = Path(netlist).read_text()
cellRe = re.compile(r"\n\s*(sg13cmos5l_\w*df\w*)\s+(\\?\S+)\s*\((.*?)\);", re.DOTALL)
flops = {}                                     # instance -> (cell, Q net)
for m in cellRe.finditer(text):
    cell, inst, body = m.groups()
    q = re.search(r"\.Q\(([^)]*)\)", body)
    flops[inst.strip()] = (cell, q.group(1).strip() if q else "?")
print(f"flip-flop instances in the netlist: {len(flops)}  ({collections.Counter(c for c,_ in flops.values())})")

# first pass: the header, mapping the id of each flop's Q to the instance
idOf = {}                                      # vcd id -> instance
scope = []
depthFlop = None
with open(vcdPath) as f:
    for line in f:
        if line.startswith("$scope"):
            scope.append(line.split()[2])
        elif line.startswith("$upscope"):
            scope.pop()
        elif line.startswith("$var"):
            parts = line.split()
            ident, name = parts[3], parts[4]
            if name == "Q" and len(scope) >= 3 and scope[-1] in flops and scope[0] == "tb":
                idOf.setdefault(ident, scope[-1])
        elif line.startswith("$enddefinitions"):
            break
        # scopes for escaped names carry a backslash: strip when matching
print(f"flop Q signals found in the waveform: {len(idOf)}")
notFound = sorted(set(flops) - set(idOf.values()))
if notFound:
    print(f"NOT checked, no Q in the waveform: {len(notFound)}")
    for inst in notFound:
        print("   ", inst, flops[inst][1])

# second pass: value changes
known = set(); last = {}; firstKnownAt = {}
t = 0
with open(vcdPath) as f:
    for line in f:
        if line.startswith("$enddefinitions"):
            break
    for line in f:
        c = line[0]
        if c == "#":
            t = int(line[1:])
        elif c in "01xXzZ":
            ident = line[1:].rstrip()
            if ident in idOf:
                last[ident] = c
                if c in "01" and ident not in known:
                    known.add(ident); firstKnownAt[ident] = t
neverKnown = [idOf[i] for i in idOf if i not in known]
endX = [idOf[i] for i in idOf if last.get(i, "x") in "xXzZ"]
print(f"never a known value during the whole run: {len(neverKnown)}")
for inst in sorted(neverKnown):
    print("   ", inst, flops.get(inst, ("?", "?"))[1])
print(f"X at the end of the run: {len(endX)}")
for inst in sorted(endX):
    print("   ", inst, flops.get(inst, ("?", "?"))[1])
late = sorted(((firstKnownAt[i], idOf[i]) for i in firstKnownAt), reverse=True)[:10]
print("last flops to become known (ns):")
for tt, inst in late:
    print(f"   {tt/1000:12.0f} ns  {inst}  {flops.get(inst, ('?','?'))[1]}")
