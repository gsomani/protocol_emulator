"""
LibreLane plugin: the steps that power and protect the IHP SRAM program memories (RM_IHPSG13_1P_64x16_c2) on the
Tiny Tapeout CMOS5L tile. Adapted from kdp1965/ihp-um-janestreet-prism (librelane_plugin_prism_pdn.py at 4f7ed2e,
Apache License 2.0; the scripts it runs are vendored in Asic/, see Asic/README.md).

LibreLane imports every module on the Python path whose name starts with ``librelane_plugin_`` (the prefix is
LibreLane's, hence this file's name). ``python -m librelane`` puts the current directory on that path, and both the
Tiny Tapeout GDS action and Tools/AsicSynth.sh run it from the project root, so nothing is installed. src/config.json
selects the flow and inserts the steps through its ``meta`` object:

    "meta": {"flow": "SramClassic",
             "substituting_steps": {"+OpenROAD.GeneratePDN": "Project.ExtendPowerStripes",
                                    "+OpenROAD.ResizerTimingPostCTS": "Project.DiodesOnSramPins"}}

* SramClassic: LibreLane's Classic flow, with each SRAM LEF replaced by a copy without the Metal4 obstruction band
  between the VDD! and VDDARRAY! segments of its supply columns (the GDS has no metal there; a stripe feeding both
  segments crosses it, and the IR-drop check would call that a short). Asic/TrimSramLef.py.
* Project.ExtendPowerStripes: the tile's PDN is one layer of vertical Metal4 stripes, and pdngen trims them around a
  macro, so nothing reaches the SRAM's Metal4 supply columns. This step moves the stripes that cross a macro onto its
  own supply columns and runs them over it, top to bottom of the core. Asic/OdbStripes.py.
* Project.DiodesOnSramPins: an antenna diode on every SRAM input pin (the SRAM LEF has no antenna data, so the
  rule-based repair cannot see those nets), then a detailed placement. Asic/OdbSramDiodes.py.
* netgen writes the SRAM's supply pin names (VDD!, ...) into its LVS JSON with a stray backslash, which is not valid
  JSON; LibreLane's LVS step gets a json.loads that repairs those escapes.
"""
import dataclasses
import importlib.util
import json
import os
import re
import types
from decimal import Decimal
from typing import List

import librelane.steps.netgen as netgenSteps
from librelane.common import Path
from librelane.config import Variable
from librelane.flows import Flow
from librelane.flows.classic import Classic
from librelane.logging import info
from librelane.steps import Step
from librelane.steps.odb import OdbpyStep
from librelane.steps.openroad import DetailedPlacement
from librelane.steps.step import CompositeStep

ASIC_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "Asic")


@Step.factory.register()
class ExtendPowerStripes(OdbpyStep):
    id = "Project.ExtendPowerStripes"
    name = "Extend Power Stripes Over Macros"

    config_vars = [
        Variable("EXTEND_STRIPES_LAYER", str, "The tile's vertical single-layer PDN layer (Metal4 on the CMOS5L tile).", default="Metal4"),
        Variable("EXTEND_STRIPES_CLEARANCE", Decimal, "Spacing kept between a drawn stripe and the other net's macro rails or tile pins.", units="µm", default=Decimal("0.24")),
        Variable("EXTEND_STRIPES_STACK_PITCH", Decimal, "Spacing of the via stacks along an SRAM power column.", units="µm", default=Decimal("10")),
        Variable("EXTEND_STRIPES_PIN_FACE_MARGIN", Decimal, "No rail via stack within this distance of a macro edge that carries pins.", units="µm", default=Decimal("3")),
        Variable("EXTEND_STRIPES_SRAM_ALL_COLUMNS", bool, "A stripe on every legal supply column of an SRAM, not only the ones the grid and the per-region minimum need.", default=False),
    ]

    def get_script_path(self):
        return os.path.join(ASIC_DIR, "OdbStripes.py")

    def get_command(self):
        return super().get_command() + [
            "--layer", self.config["EXTEND_STRIPES_LAYER"],
            "--clearance", str(self.config["EXTEND_STRIPES_CLEARANCE"]),
            "--stack-pitch", str(self.config["EXTEND_STRIPES_STACK_PITCH"]),
            "--pin-face-margin", str(self.config["EXTEND_STRIPES_PIN_FACE_MARGIN"]),
            "--sram-all-columns" if self.config["EXTEND_STRIPES_SRAM_ALL_COLUMNS"] else "--sram-grid-columns",
        ]


class SramPinDiodePlacement(OdbpyStep):
    id = "Project.SramPinDiodePlacement"
    name = "Diodes on SRAM Input Pins"

    def get_script_path(self):
        return os.path.join(ASIC_DIR, "OdbSramDiodes.py")

    def get_command(self) -> List[str]:
        cell, pin = self.config["DIODE_CELL"].split("/")
        return super().get_command() + ["--diode-cell", cell, "--diode-pin", pin, "--macro-prefix", "RM_IHPSG13"]


@Step.factory.register()
class DiodesOnSramPins(CompositeStep):
    id = "Project.DiodesOnSramPins"
    name = "Diodes on SRAM Pins"
    Steps = [SramPinDiodePlacement, DetailedPlacement]


# ---- netgen's LVS JSON: "\VDD!" is not a valid JSON escape; double such backslashes before parsing
BAD_ESCAPE = re.compile(r'\\(\\|[^"\\/bfnrtu])')


def loadsRepairingEscapes(text, *args, **kwargs):
    try:
        return json.loads(text, *args, **kwargs)
    except json.JSONDecodeError:
        repaired = BAD_ESCAPE.sub(lambda m: "\\\\" if m.group(1) == "\\" else "\\\\" + m.group(1), text)
        return json.loads(repaired, *args, **kwargs)


netgenSteps.json = types.SimpleNamespace(loads=loadsRepairingEscapes, load=json.load, dumps=json.dumps, dump=json.dump,
                                         JSONDecodeError=json.JSONDecodeError)

# ---- the SRAM LEFs without the obstruction band in their supply columns
trimSpec = importlib.util.spec_from_file_location("TrimSramLef", os.path.join(ASIC_DIR, "TrimSramLef.py"))
TrimSramLef = importlib.util.module_from_spec(trimSpec)
trimSpec.loader.exec_module(TrimSramLef)


@Flow.factory.register()
class SramClassic(Classic):
    """Classic, with every macro LEF that has an obstruction band in a supply column replaced by a trimmed copy in
    <run dir>/trimmed_lef/ (the PIN sections are unchanged)."""

    def run(self, initial_state, **kwargs):
        layer = self.config.get("EXTEND_STRIPES_LAYER") or "Metal4"
        outDir = os.path.join(self.run_dir, "trimmed_lef")
        macros = dict(self.config.get("MACROS") or {})
        changed = False
        for name, macro in list(macros.items()):
            lefs = []
            for lef in macro.lef:
                with open(lef) as f:
                    text = f.read()
                trimmed, report = TrimSramLef.trim(text, layer)
                if trimmed == text:
                    lefs.append(lef)
                    continue
                os.makedirs(outDir, exist_ok=True)
                out = os.path.join(outDir, os.path.basename(str(lef)))
                with open(out, "w") as f:
                    f.write(trimmed)
                info(f"[SramClassic] {name}: {report[0].split(': ', 1)[1]}; using {out}")
                lefs.append(Path(out))
                changed = True
            if lefs != list(macro.lef):
                macros[name] = dataclasses.replace(macro, lef=lefs)
        if changed:
            self.config = self.config.copy(MACROS=macros)
            if getattr(self, "config_resolved_path", None):
                with open(self.config_resolved_path, "w") as f:
                    f.write(self.config.dumps())
        return super().run(initial_state, **kwargs)


__all__ = ["ExtendPowerStripes", "DiodesOnSramPins", "SramClassic"]
