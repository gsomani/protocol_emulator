# Asic/: the hardening flow's additions for the SRAM macros

The ASIC has six IHP SRAM macros: the two program memories, `RM_IHPSG13_1P_64x16_c2` (`PROG_SRAM` in `src/PioAsicTop.sv`;
`src/Pio/PioProgramSram.sv`), and the four FIFOs, the dual-port `RM_IHPSG13_2P_64x32_c2` (`FIFO_SRAM`;
`src/Pio/PioFifo.sv`). Both have their signal pins on the bottom edge and the same Metal4 supply columns. The stock Tiny Tapeout flow places no macros and cannot power them on the CMOS5L tile,
so the flow gets three additions. `src/config.json` turns them on (its `meta` object, `MACROS`, `PDN_CFG`), and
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

The macros are turned over (`FS`) so that their pins, on the bottom edge of the LEF, face the logic. Engine 0's three sit
along the bottom of the core (TX FIFO, RX FIFO, program memory, left to right) and engine 1's in a second row about 80 µm
above, at the same x. A tile stripe that `ExtendPowerStripes` moves onto a macro's supply column then lies on the column
of the macro above it too, and the band between the rows takes the wiring of the lower row's pins. The top edge, where
the tile's pins are, stays clear.

## Origin and licence

`OdbStripes.py`, `OdbSramDiodes.py` and `TrimSramLef.py` are copied from
[kdp1965/ihp-um-janestreet-prism](https://github.com/kdp1965/ihp-um-janestreet-prism) at commit `4f7ed2e`
(`odb_stripes.py`, `odb_sram_diodes.py`, `trim_sram_lef.py`), with a header line added. The plugin and `src/PdnCfg.tcl`
are adapted from that project's `librelane_plugin_prism_pdn.py` and `pdn_cfg.tcl` fix. That project is under the
Apache License 2.0, a copy of which is in `LICENSE.Prism`. `src/PdnCfg.tcl` is LibreLane's own script (Apache 2.0) with
its last part removed.
