# Asic/: the hardening flow's additions for the SRAM macros

The ASIC has four IHP SRAM macros: the two program memories, `RM_IHPSG13_1P_64x16_c2` (`PROG_SRAM` in `src/PioAsicTop.sv`;
`src/Pio/PioProgramSram.sv`), and the two TX FIFOs, the dual-port `RM_IHPSG13_2P_64x32_c2` (`FIFO_SRAM`;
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

The macros are placed by hand (`MACROS` in `src/config.json`): the routing layers stop at Metal4, which the macros
block, and every macro's supply columns must line up with the stripes `ExtendPowerStripes` runs the full height of the
core, which a macro placer does not know. Engine 0's two sit along the bottom of the core at the right (TX FIFO, then
program memory), turned over (`FS`) so that their pins, on the bottom edge of the LEF, face up; engine 1's sit in a row
along the top at the same x, unturned (`N`), pins facing down. Mirroring in y keeps a macro's columns where they were,
so a stripe moved onto a column of one row lies on the column of the macro in the other row too. Both rows' pins face
the band of logic between them, about 520 µm tall, and the left 760 µm of the core is free from bottom to top, with the
tile's 43 pins above it (on the top edge at x = 30–191 µm). 10 µm between the macros of a row.

**Why only the TX FIFOs.** With all four FIFOs in macros (2026-12-12) global routing failed twice. The macros block
every routing layer over a fifth of the core, which left 478,000 routing resources against about 684,000 without them,
and the wires to their pins (150 on each FIFO, along its 703 µm edge) raised the demand to 402,000: 84 %, where a
design with no FIFO macros had used 47 %. Stacking the rows 80 µm apart gave 14,734 overflowing cells (and the program
memories overlapped the RX FIFOs by 23 µm); engine 1's row at the top gave 47,901. So the RX FIFOs are flops again,
16 words (`RX_FIFO_DEPTH` in `src/PioAsicTop.sv`): an RX FIFO holds only what the engine pushes before the host reads
it, and a USB answer is 8 words. The TX FIFOs stay macros, since a data frame of up to 64 words waits in one for its
checksum. `GRT_ALLOW_CONGESTION` is 0, so congestion stops the flow at global routing instead of at detailed routing.

## Origin and licence

`OdbStripes.py`, `OdbSramDiodes.py` and `TrimSramLef.py` are copied from
[kdp1965/ihp-um-janestreet-prism](https://github.com/kdp1965/ihp-um-janestreet-prism) at commit `4f7ed2e`
(`odb_stripes.py`, `odb_sram_diodes.py`, `trim_sram_lef.py`), with a header line added. The plugin and `src/PdnCfg.tcl`
are adapted from that project's `librelane_plugin_prism_pdn.py` and `pdn_cfg.tcl` fix. That project is under the
Apache License 2.0, a copy of which is in `LICENSE.Prism`. `src/PdnCfg.tcl` is LibreLane's own script (Apache 2.0) with
its last part removed.
