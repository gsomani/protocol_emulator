# ASIC: getting the SRAM build through routing

Status on 2026-12-19: **`cmos5l` is the submission and passes `gds`.** The SRAM build got through routing on 2026-12-15
(`synthArea-fp-ant`, merged: the gds workflow, the gate-level test of the routed netlist (`gl_test`) and the Tiny Tapeout
precheck all passed, https://github.com/gsomani/protocol_emulator/actions/runs/49472308517). Since then the 10BASE-T PHY, the
60 MHz chip clock with the core on its half (`ClockHalf`) and the 3 Mbaud host link went on, and `gds` passes on the merge
(259cac5, 1 h 26 min). The precheck has not been run on the final `cmos5l`: it is a manual job, and the first item below.

## Where things stand

| Branch or tag | Design | CI |
|---|---|---|
| `cmos5l` (the only branch) | SRAM macros: 2 program memories (`RM_IHPSG13_1P_64x16_c2`) and 2 TX FIFOs (`RM_IHPSG13_2P_64x32_c2`, 64 words); RX FIFOs 16 words of flops; 64-word frames to the chip, 16 from it; USB runs on the chip; the 10BASE-T PHY (60 MHz chip clock, core on `clkHalf` at 30 MHz, `ui[7]` strap); host link 3 Mbaud | `gds`, `gl_test` (4 of 4, with the 10BASE-T loopback) pass on 259cac5; precheck not run |
| tag `cmos5lFallback` (`b8d07c3`, 2026-12-18) | The same SRAM build without the PHY: 30 MHz chip clock, host link before the 3 Mbaud change | Not re-run since the tag |

The old no-macro reference build (`gdsRef`: 4-word FIFOs and frames, no USB) no longer exists as a branch.
Which of the two to ship is in `Fpga/Ethernet/TODO.md`.

Sign-off of the SRAM build alone (436a137, 2026-12-15, 30 MHz, before the PHY):

| Check | Result |
|---|---|
| Global routing | 0 overflow (Metal3 about 45 %), wire 1.50 m |
| Setup, worst slack | slow +4.25 ns, typical +15.2 ns, fast +21.7 ns (30 MHz) |
| Hold, worst slack | +0.19 ns, no violations |
| KLayout DRC, LVS, routing DRC | 0, 0, 0 |
| Antenna | 0 nets (1 before the antenna-repair settings) |
| IR drop | 75 µV |
| Max slew / max cap | 10 / 5 warnings, not errors |
| Area | 50.3 % of the core |

## How it got there

Each change, in order, with what the next run showed (details in each setting's comment in `src/config.json`):

| Commit | Change | Result |
|---|---|---|
| 33239c9 | `SYNTH_STRATEGY` `AREA 0` (was `DELAY 4`) | Global routing 20 cells over (was 27k) |
| d72f71a | `GRT_ADJUSTMENT` 0.3 → 0.25 | Routes; IR-drop check: VPWR/VGND short (PSM-0043) in a sliver of cell rows beside the program memories |
| 787d361 | `FP_MACRO_HORIZONTAL_HALO` 2.0 → 5.2 | No short; Magic DRC: 76,906 errors, all inside the SRAMs |
| f642527, 070edb1 | KLayout DRC on, Magic DRC off | DRC clean; slow-corner setup −0.027 ns on the `rst_n` input path |
| f79a43d | `rst_n` through a two-flop synchroniser | Setup fixed, but routing reshuffled: 6,210 cells over |
| 7ff9455 | New floorplan: macros in one row along the bottom (`Asic/README.md`) | Everything passes; 1 antenna net |
| 436a137 | Antenna repair: 6 passes, 20 % margin | 0 antenna nets; precheck passes |

Routing is chaotic: a small RTL change reshuffles placement. Tried on the old floorplan before the new one, all still
over at global routing: `GRT_ADJUSTMENT` 0.2 (3,524 cells), density 50 (2,020), both (954), density 45 and 0.2 (602).

Sign-off of the chip with the PHY (the `gds` run on e28b103, 2026-12-18; the later runs passed): no setup or hold violations in
the three corners; the slow corner allows `clk` 137.3 MHz (60 needed) and `clkHalf` 33.5 MHz (30 needed, about 11 % margin);
KLayout DRC and LVS clear; max slew 22 and max capacitance 6 warnings in the slow corner (`Fpga/Ethernet/TODO.md`).

## Still to do

1. Start the Tiny Tapeout precheck on `cmos5l` (a manual `workflow_dispatch` run of the gds workflow, about 10 minutes after gds).
2. `make formalNetlist` (`Formal/AsicNetlist.eqy`): equivalence of the routed netlist with the RTL, on the latest gds run
   (`make gdsNetlist` fetches it). No result is recorded here.
3. Review `RUN_KLAYOUT_DRC` 1 / `RUN_MAGIC_DRC` 0: they are in the part of `src/config.json` the template marks "DO NOT
   CHANGE". The precheck, which runs the KLayout deck, passes.
4. Idea for later, not this tapeout: `BAUD` is fixed at synthesis, now 3 Mbaud (10 core clocks a bit at 30 MHz). `ui_in[6:1]` are
   unused (`ui_in[7]` is the PHY strap), so two of them read at reset could pick the host link's rate (for example 3 Mbaud as
   today, or 1 or 0.115 Mbaud for a bridge that cannot do 3). Needs a new gds run.

## How to check a design locally

- `make loaderSim`: all simulation testbenches. The ASIC testbench settings come from `src/PioAsicTop.sv` (the `Makefile`'s
  `asicParam`); the USB ASIC testbenches only run when the FIFOs hold a USB packet (`asicUsb`).
- `make lint`, `make asicSrcCheck`.
- `make asicSynth`: synthesis only (about a minute). Placement and routing do not run locally: LibreLane in podman cannot
  read its mounts with SELinux enforcing. Use the synth workflow.
- To analyse congestion from a failed run: download the `GDS_logs` (gds) or `synth_logs` (synth) artifact; the placed
  DEF is in `runs/wokwi/*-openroad-resizertimingpostcts/`.

## Notes

- A `gds` run takes about 1 h 30 min on `cmos5l`; the `gl_test` of the routed netlist about 35 minutes for its four cocotb tests.
- A push cancels the in-progress gds run on the same branch (`concurrency` in `.github/workflows/gds.yaml`).
- Timing is signed off for the chip with the PHY (60 MHz `clk`, 30 MHz `clkHalf`, above) and was for the SRAM build alone (+4.25 ns in the
  slow corner at 30 MHz). The precheck runs only in manual (`workflow_dispatch`) gds runs and takes about 10 min after gds.
