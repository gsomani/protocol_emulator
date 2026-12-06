#!/usr/bin/env bash
# ASIC synthesis the way the gds workflow (TinyTapeout/tt-gds-action@ttihp27a) runs it, up to and including Yosys.Synthesis: the same
# steps and LibreLane version, then LibreLane stops (minutes instead of a GDS run's hours).
#
#   CI gds (tt-gds-action)                         here
#   Python 3.11                                    Python 3.11 in <out>/venv (uv fetches the interpreter into <out>/python)
#   tt-support-tools main, its requirements.txt    the same, cloned into <out>/work/tt (its commit is printed)
#   tt_tool.py --create-user-config --pdk ...      the same
#   pip install librelane==3.1.0.dev8              the same (the action's default for ihp-sg13cmos5l)
#   tt_tool.py --harden: python -m librelane       the same command, with --to Yosys.Synthesis, and the tools from:
#     --dockerized ... src/config_merged.json        LIBRELANE_DOCKERIZED=1 (.github/workflows/synth.yaml): LibreLane's container
#                                                      image, as the gds workflow, and the PDK version LibreLane pins (ciel, into
#                                                      <out>/pdk): the same netlist as a GDS run's synthesis
#                                                    otherwise (make asicSynth): yosys from PyPI (pyosys, the version in that
#                                                      image), Verilator from the PATH (lint only), and the PDK installed in
#                                                      PDK_ROOT (~/.ciel) as is (--manual-pdk): no container, no PDK download
#
# The netlist and the sources it was synthesised from are copied to <gds dir> in the layout of a GDS run's tt_submission artifact, for
# make formalNetlist.
#
# Usage (from the repository root): Tools/AsicSynth.sh <out dir> <gds dir>
set -euo pipefail

out=$1
gdsDir=$2
PDK_NAME=ihp-sg13cmos5l
LIBRELANE_VERSION=${LIBRELANE_VERSION:-3.1.0.dev8}    # tt-gds-action's default for ihp-sg13cmos5l
PYOSYS_VERSION=0.66            # the yosys in LibreLane 3.1.0.dev8's image (the gds run's synthesis log: Yosys 0.66)
TOOLS_REPO=https://github.com/TinyTapeout/tt-support-tools.git
DESIGN=tt_um_pioEmulator
dockerized=${LIBRELANE_DOCKERIZED:-0}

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

# ---- the project as the action sees it: info.yaml, docs/ and src/ (fresh copies)
mkdir -p "$work/src" "$work/docs"
find "$work/src" -mindepth 1 -delete
cp info.yaml "$work/"
cp src/*.v src/config.json "$work/src/"
cp -r docs/. "$work/docs/"

cd "$work"
"$out/venv/bin/python" tt/tt_tool.py --create-user-config --pdk "$PDK_NAME"

# ---- LibreLane, as tt_tool.py --harden runs it, up to synthesis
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
echo "tt-support-tools $(git -C tt log -1 --format='%h %cs'), LibreLane $LIBRELANE_VERSION, $tools"
"$out/venv/bin/python" -m librelane "${toolArgs[@]}" --pdk "$PDK_NAME" \
    --run-tag wokwi --force-run-dir runs/wokwi --to Yosys.Synthesis src/config_merged.json

synthDir=$(ls -d runs/wokwi/*-yosys-synthesis)
cd "$root"

# ---- the artifact layout make formalNetlist reads
mkdir -p "$gdsDir/src" "$gdsDir/tt_submission"
find "$gdsDir/src" "$gdsDir/tt_submission" -mindepth 1 -delete
cp "$work"/src/*.v "$work"/src/*.json "$gdsDir/src/"
cp "$work/$synthDir/$DESIGN.nl.v" "$gdsDir/tt_submission/$DESIGN.v"
cp "$work/$synthDir/yosys-synthesis.log" "$gdsDir/tt_submission/" 2> /dev/null || true
printf '{"commit": "%s", "dirty": %s}\n' "$(git rev-parse HEAD)" "$(git diff --quiet HEAD -- src info.yaml && echo false || echo true)" \
    > "$gdsDir/tt_submission/commit_id.json"
echo "netlist: $gdsDir/tt_submission/$DESIGN.v"
grep -h -m1 "Chip area for" "$work/$synthDir"/reports/*.rpt "$work/$synthDir"/*.log 2> /dev/null | head -1 || true
