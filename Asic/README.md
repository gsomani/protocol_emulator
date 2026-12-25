# Asic/: the hardening flow's additions for the SRAM macros

The ASIC has four IHP SRAM macros: the two program memories, `RM_IHPSG13_1P_64x16_c2` (`PROG_SRAM` in `src/PioAsicTop.sv`;
`src/Pio/PioProgramSram.sv`), and the two TX FIFOs, the dual-port `RM_IHPSG13_2P_64x32_c2` (`FIFO_SRAM`;
`src/Pio/PioFifo.sv`). Both have their signal pins on the bottom edge and supply columns on Metal4 (`VDD!`, `VDDARRAY!`, `VSS!`), at different places and widths in the two. The stock Tiny Tapeout flow places no macros and cannot power them on the CMOS5L tile,
so the flow gets the additions below. `src/config.json` turns them on (its `meta` object, `MACROS`, `PDN_CFG`), and
`librelane_plugin_PioSram.py` in the project root defines them. LibreLane imports any module named `librelane_plugin_*`
from the directory it runs in, which is the project root in the Tiny Tapeout GDS action and in `Tools/AsicSynth.sh`.

| Piece | What it does | Why |
|---|---|---|
| `src/PdnCfg.tcl` | LibreLane's PDN script without its per-macro grid | The tile's PDN is one layer of vertical Metal4 stripes. A macro grid then has no shapes, and pdngen stops with PDN-0233 |
| `Project.ExtendPowerStripes` (`OdbStripes.py`) | Moves the tile stripes that cross a macro onto its own Metal4 supply columns and runs them over it, bottom to top of the core | pdngen trims stripes around a macro, so nothing else reaches the SRAM's supply columns |
| `SramClassic` (`TrimSramLef.py`) | LibreLane's Classic flow with each SRAM LEF replaced by a copy without the Metal4 obstruction band between the VDD! and VDDARRAY! segments of a column | The GDS has no metal in that band. A stripe that feeds both segments crosses it, and the IR-drop check reports that as a short |
| `Project.DiodesOnSramPins` (`OdbSramDiodes.py`) | An antenna diode on every SRAM input pin | The SRAM LEF has no antenna data, so the rule-based antenna repair cannot see those nets |
| netgen JSON repair (in the plugin) | Doubles the stray backslash netgen writes before `VDD!` in its LVS JSON | Otherwise LibreLane's LVS step fails to parse its own report |
| `RM_IHPSG13_1P_64x16_c2.vh`, `RM_IHPSG13_2P_64x32_c2.vh` | The macros' ports as black boxes | The views the linter reads for the macros |

The macros are placed by hand (`MACROS` in `src/config.json`): the routing layers stop at Metal4, which the macros
block, and every macro's supply columns must line up with the stripes `ExtendPowerStripes` runs the full height of the
core, which a macro placer does not know. The macros sit in one row along the bottom of the core, turned over (`FS`) so
that their pins, on the bottom edge of the LEF, face up: engine 0's TX FIFO (x 7.68 µm), a program memory (x 720.48 µm)
and engine 1's TX FIFO (x 967.2 µm). The other program memory sits at the top at the same x, unturned (`N`), pins
facing down. So every full-height stripe crosses macros of one type only (mirroring in y keeps a macro's columns where
they were), each engine's logic sits over its FIFO, and the wiring to the pins runs mostly vertically (Metal2/Metal4)
instead of along Metal3, the only horizontal routing layer, between two macro rows. The gaps between the macros (about
9.9 µm) and from the left edge (4.8 µm) are under twice `FP_MACRO_HORIZONTAL_HALO` (5.2 µm), so no sliver of cell rows is
left between them: pdngen gives a sliver thin stripes whose rail vias short VPWR to VGND (PSM-0043). The top edge,
with the tile's pins (x 30–191 µm), stays clear.

```
 y 703 ┌──────────────────────────────────────────────────────────────────┐
       │ pins (x 30-191)                         [prog mem 1, N]          │
       │                                                                  │
       │                standard cells (engines, link, RX FIFOs)          │
       │                                                                  │
       │ [ TX FIFO 0, FS            ] [prog mem 0, FS] [ TX FIFO 1, FS   ]│
 y 0   └──────────────────────────────────────────────────────────────────┘
        x 0                                                       x 1720
```

An earlier floorplan (engine 0's macros along the bottom at the right, engine 1's in a row along the top) overflowed
global routing on Metal3 by thousands of cells; placement density and `GRT_ADJUSTMENT` only reduced it (`Asic/TODO.md`).

**Other flow settings for the SRAM build** (`src/config.json`, each with its reason there): `SYNTH_STRATEGY` `AREA 0`
(less logic to route), `GRT_ADJUSTMENT` 0.25, `FP_MACRO_HORIZONTAL_HALO` 5.2, detailed routing's antenna repair at 6
passes with a 20 % margin, and **KLayout DRC instead of Magic DRC** (`RUN_KLAYOUT_DRC` 1, `RUN_MAGIC_DRC` 0, as the prism
project does): Magic's rules reject the IHP SRAM macros themselves (76,906 errors, all inside them), while the KLayout
deck is the one the Tiny Tapeout precheck runs. `RUN_KLAYOUT_DRC` is in the part of the file the template marks
"DO NOT CHANGE". `rst_n` reaches the logic through a two-flop synchroniser (`src/PioAsicTop.sv`), which took the pin's
input delay off the worst setup path.

**Why only the TX FIFOs.** With all four FIFOs in macros (2026-12-12) global routing failed twice. The macros block
every routing layer over a fifth of the core, which left 478,000 routing resources against about 684,000 without them,
and the wires to their pins (150 on each FIFO, along its 703 µm edge) raised the demand to 402,000: 84 %, where a
design with no FIFO macros had used 47 %. Stacking the rows 80 µm apart gave 14,734 overflowing cells (and the program
memories overlapped the RX FIFOs by 23 µm); engine 1's row at the top gave 47,901. So the RX FIFOs are flops again,
16 words (`RX_FIFO_DEPTH` in `src/PioAsicTop.sv`): an RX FIFO holds only what the engine pushes before the host reads
it, and a USB answer is 8 words; an engine that needs more joins its FIFOs (`joinRx`: the TX FIFO's 64-word macro as its RX
FIFO, as the Ethernet receiver does). The TX FIFOs stay macros, since a data frame of up to 64 words waits in one for its
checksum. `GRT_ALLOW_CONGESTION` is 0, so congestion stops the flow at global routing instead of at detailed routing.

## Origin and licence

`OdbStripes.py`, `OdbSramDiodes.py` and `TrimSramLef.py` are copied from
[kdp1965/ihp-um-janestreet-prism](https://github.com/kdp1965/ihp-um-janestreet-prism) at commit `4f7ed2e`
(`odb_stripes.py`, `odb_sram_diodes.py`, `trim_sram_lef.py`), with a header line added. The plugin and `src/PdnCfg.tcl`
are adapted from that project's `librelane_plugin_prism_pdn.py` and `pdn_cfg.tcl` fix. That project is under the
Apache License 2.0, a copy of which is in `LICENSE.Prism`. `src/PdnCfg.tcl` is LibreLane's own script (Apache 2.0) with
its last part removed.
