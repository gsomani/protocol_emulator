#!/usr/bin/env bash
# ASIC synthesis the way the gds workflow (TinyTapeout/tt-gds-action@ttihp27a) runs it, up to and including Yosys.Synthesis: the same
# steps and LibreLane version, then LibreLane stops (minutes instead of a GDS run's hours). LIBRELANE_TO=<step id> runs on to a later
# step of the flow instead, e.g. OpenROAD.GlobalRouting (.github/workflows/synth.yaml: floorplan, PDN, placement, the resizer's
# repair, CTS, the timing repair after it and global routing); any step after synthesis needs OpenROAD, so the container
# (LIBRELANE_DOCKERIZED=1).
#
#   CI gds (tt-gds-action)                         here
#   Python 3.11                                    Python 3.11 in <out>/venv (uv fetches the interpreter into <out>/python)
#   tt-support-tools main, its requirements.txt    the same, cloned into <out>/work/tt (its commit is printed)
#   tt_tool.py --create-user-config --pdk ...      the same
#   pip install librelane==3.1.0rc1                the same (the action's default for ihp-sg13cmos5l)
#   tt_tool.py --harden: python -m librelane       the same command, with --to Yosys.Synthesis (or LIBRELANE_TO), and the tools from:
#     --dockerized ... src/config_merged.json        LIBRELANE_DOCKERIZED=1 (.github/workflows/synth.yaml): LibreLane's container
#                                                      image, as the gds workflow, and the PDK version LibreLane pins (ciel, into
#                                                      <out>/pdk): the same netlist as a GDS run's synthesis
#                                                    otherwise (make asicSynth): yosys from PyPI (pyosys, the version in that
#                                                      image), Verilator from the PATH (lint only), and the PDK installed in
#                                                      PDK_ROOT (~/.ciel) as is (--manual-pdk): no container, no PDK download
#
# The netlist of the last step LibreLane completed (Yosys.Synthesis's, or a later step's, with the buffers, clock tree and hold
# repair it added) and the sources it was synthesised from are copied to <gds dir> in the layout of a GDS run's tt_submission
# artifact, for make formalNetlist and the gate-level tests. Past synthesis, the metrics of that step go to
# <gds dir>/tt_submission/stats/metrics.json too. If a step after synthesis fails (e.g. global routing), the netlist of the last
# step that completed is still copied, then the script exits with LibreLane's status.
#
# Usage (from the repository root): Tools/AsicSynth.sh <out dir> <gds dir>
set -euo pipefail

out=$1
gdsDir=$2
PDK_NAME=ihp-sg13cmos5l
LIBRELANE_VERSION=${LIBRELANE_VERSION:-3.1.0rc1}    # tt-gds-action@ttihp27a's default for ihp-sg13cmos5l
PYOSYS_VERSION=0.71            # the yosys in LibreLane 3.1.0rc1's image (its nix-eda 8.0.0 pins yosys 0.71)
TOOLS_REPO=https://github.com/TinyTapeout/tt-support-tools.git
DESIGN=tt_um_pioEmulator
dockerized=${LIBRELANE_DOCKERIZED:-0}
stopAt=${LIBRELANE_TO:-Yosys.Synthesis}
if [ "$stopAt" != Yosys.Synthesis ] && [ "$dockerized" != 1 ] && ! command -v openroad > /dev/null; then
    echo "LIBRELANE_TO=$stopAt needs OpenROAD: set LIBRELANE_DOCKERIZED=1 or put openroad on the PATH" >&2
    exit 1
fi

root=$(pwd)
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$out/work

# ---- Python 3.11 with tt-support-tools' requirements and LibreLane
if [ ! -x "$out/venv/bin/python" ]; then
    python3 -m venv "$out/uvVenv"
    "$out/uvVenv/bin/pip" -q install uv
    UV_PYTHON_INSTALL_DIR=$out/python "$out/uvVenv/bin/uv" venv -q --python 3.11 "$out/venv"
fi
export PATH=$out/venv/bin:$PATH        # as setup-python does: tt_tool.py runs yowasp-yosys from the PATH
mkdir -p "$work"
if [ -d "$work/tt/.git" ]; then
    git -C "$work/tt" fetch -q --depth 1 origin main
    git -C "$work/tt" checkout -q --detach FETCH_HEAD
else
    GIT_LFS_SKIP_SMUDGE=1 git clone -q --depth 1 "$TOOLS_REPO" "$work/tt"
fi
pip=(env VIRTUAL_ENV="$out/venv" "$out/uvVenv/bin/uv" pip install -q)
"${pip[@]}" -r "$work/tt/requirements.txt" "librelane==$LIBRELANE_VERSION"
# without the container, LibreLane runs its yosys steps in Python (pyosys): the yosys wheel of the version in LibreLane's image
[ "$dockerized" = 1 ] || "${pip[@]}" "pyosys==$PYOSYS_VERSION"

# ---- the project as the action sees it: info.yaml, docs/, src/, and the LibreLane plugin with its scripts (fresh copies;
# python -m librelane finds librelane_plugin_*.py in the directory it runs from, the project root in the action)
mkdir -p "$work/src" "$work/docs" "$work/Asic"
find "$work/src" "$work/Asic" -mindepth 1 -delete
cp info.yaml librelane_plugin_*.py "$work/"
cp -r src/. "$work/src/"
cp -r docs/. "$work/docs/"
cp -r Asic/. "$work/Asic/"

cd "$work"
"$out/venv/bin/python" tt/tt_tool.py --create-user-config --pdk "$PDK_NAME"

# ---- LibreLane, as tt_tool.py --harden runs it, up to synthesis (or $stopAt)
if [ "$dockerized" = 1 ]; then
    export PDK_ROOT=$out/pdk
    mkdir -p "$PDK_ROOT"
    toolArgs=(--pdk-root "$PDK_ROOT" --docker-no-tty --dockerized --pdk-root "$PDK_ROOT")
    tools="LibreLane's container image"
else
    export PDK_ROOT=${PDK_ROOT:-$HOME/.ciel}
    toolArgs=(--manual-pdk --pdk-root "$PDK_ROOT")
    tools="pyosys $PYOSYS_VERSION, PDK in $PDK_ROOT"
fi
mkdir -p runs/wokwi
find runs/wokwi -mindepth 1 -delete      # as tt_tool.py --harden: a fresh run (LibreLane would number on after an old one)
echo "tt-support-tools $(git -C tt log -1 --format='%h %cs'), LibreLane $LIBRELANE_VERSION, $tools, up to $stopAt"
status=0
"$out/venv/bin/python" -m librelane "${toolArgs[@]}" --pdk "$PDK_NAME" \
    --run-tag wokwi --force-run-dir runs/wokwi --to "$stopAt" src/config_merged.json || status=$?

# a step after synthesis failing (e.g. placement) still leaves the netlist: copy it out, then exit with LibreLane's status
synthDir=$(ls -d runs/wokwi/*-yosys-synthesis 2> /dev/null || true)
if [ -z "$synthDir" ] || [ ! -f "$synthDir/$DESIGN.nl.v" ]; then
    echo "LibreLane failed before Yosys.Synthesis wrote a netlist (exit $status)" >&2
    exit $((status ? status : 1))
fi
lastDir=$(dirname "$(ls -d runs/wokwi/[0-9]*-*/state_out.json | sort -V | tail -1)")     # the last step that completed
# the netlist to hand on: the last completed step's (its state's nl, e.g. after CTS and the resizer's repairs: what the gds run's
# gl_test would simulate, up to the routing), else Yosys.Synthesis's
netlist=$synthDir/$DESIGN.nl.v
if [ "$lastDir" != "$synthDir" ]; then
    last=$(python3 -I -c 'import json, sys; p = json.load(open(sys.argv[1])).get("nl") or ""; i = p.find("runs/wokwi/"); print(p[i:] if i >= 0 else "")' \
        "$lastDir/state_out.json")
    if [ -n "$last" ] && [ -f "$last" ]; then netlist=$last; fi
fi
cd "$root"

# ---- the artifact layout make formalNetlist reads
mkdir -p "$gdsDir/src" "$gdsDir/tt_submission"
find "$gdsDir/src" "$gdsDir/tt_submission" -mindepth 1 -delete
cp -r "$work"/src/. "$gdsDir/src/"; cp "$work/info.yaml" "$gdsDir/"
cp "$work/$netlist" "$gdsDir/tt_submission/$DESIGN.v"
cp "$work/$synthDir/yosys-synthesis.log" "$gdsDir/tt_submission/" 2> /dev/null || true
printf '{"commit": "%s", "dirty": %s}\n' "$(git rev-parse HEAD)" "$(git diff --quiet HEAD -- src info.yaml && echo false || echo true)" \
    > "$gdsDir/tt_submission/commit_id.json"
echo "netlist: $gdsDir/tt_submission/$DESIGN.v (from $netlist)"
# the area of the final mapped netlist: reports/stat.rpt (the log's last "Chip area"); the log's first one, also in post_dff.rpt, is an
# early estimate, about 2.5 times too small. The SRAM macros are not in it ("Area ... is unknown"): see their .lib files.
area=$(grep -h "Chip area for" "$work/$synthDir/reports/stat.rpt" 2> /dev/null | tail -1 || true)
[ -n "$area" ] || area=$(grep -h "Chip area for" "$work/$synthDir"/*.log 2> /dev/null | tail -1 || true)
[ -n "$area" ] && echo "standard cells, the SRAM macros not included: ${area#"${area%%[! ]*}"}"
true
if [ "$lastDir" != "$synthDir" ]; then
    mkdir -p "$gdsDir/tt_submission/stats"
    python3 -I -c 'import json, sys; json.dump(json.load(open(sys.argv[1]))["metrics"], open(sys.argv[2], "w"), indent=1)' \
        "$work/$lastDir/state_out.json" "$gdsDir/tt_submission/stats/metrics.json"
    python3 -I - "$gdsDir/tt_submission/stats/metrics.json" "$(basename "$lastDir")" <<'PY'
import json, sys
metrics = json.load(open(sys.argv[1]))
def show(key, label):
    if key in metrics:
        print(f"{label:<32}{metrics[key]}")
print(f"after {sys.argv[2]}:")
show("design__instance__count", "instances")
show("design__instance__utilization", "utilization")
show("timing__setup__ws", "setup worst slack (ns)")
show("timing__setup_vio__count", "setup violations")
show("design__power_grid_violation__count", "power grid violations")
# the timing figures are those of the last STA before this step (OpenROAD.STAMidPNR's)
PY
fi
if [ "$status" != 0 ]; then
    echo "LibreLane failed after synthesis (exit $status), in the step after $(basename "$lastDir"); the netlist above is from $netlist" >&2
    exit "$status"
fi
