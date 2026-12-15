# ASIC: getting the SRAM build through routing

Status on 2026-12-15: **the SRAM build passes.** Branch `synthArea-fp-ant` (to be merged into `cmos5l`) passes the
gds workflow, the gate-level test of the routed netlist (`gl_test`) and the Tiny Tapeout precheck
(https://github.com/gsomani/protocol_emulator/actions/runs/49472308517).

## Where things stand

| Branch | Design | CI |
|---|---|---|
| `cmos5l` + `synthArea-fp-ant` | SRAM macros: 2 program memories (`RM_IHPSG13_1P_64x16_c2`) and 2 TX FIFOs (`RM_IHPSG13_2P_64x32_c2`, 64 words); RX FIFOs 16 words of flops; 64-word frames to the chip, 16 from it; USB runs on the chip | **Everything passes**: gds, `gl_test`, precheck |
| `gdsRef` | No macros (41a74cc's `src/config.json`), 4-word FIFOs and frames, 30 MHz. No USB (a USB packet needs 18 words) | Everything passes. The fallback GDS |

**Do not merge `gdsRef` into `cmos5l`**: it would drop USB from the chip.

Sign-off of `synthArea-fp-ant` (436a137):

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

## Still to do

1. `make formalNetlist` (`formal/AsicNetlist.eqy`): equivalence of the routed netlist with the RTL. Not yet run.
2. Review `RUN_KLAYOUT_DRC` 1 / `RUN_MAGIC_DRC` 0: they are in the part of `src/config.json` the template marks "DO NOT
   CHANGE". The precheck, which runs the KLayout deck, passes.
3. Idea for later, not this tapeout: `BAUD` is fixed at synthesis. `ui_in[7:1]` are unused, so two of them read at
   reset could pick the host link's rate (00 = 115200 as today, then 1, 2, 3 Mbaud: 30, 15, 10 clocks a bit at 30 MHz).
   Depends on what the demo board's USB-serial bridge supports, and needs a new gds run.

## How to check a design locally

- `make loaderSim`: all simulation testbenches. The ASIC testbench settings come from `src/PioAsicTop.sv` (the `Makefile`'s
  `asicParam`); the USB ASIC testbenches only run when the FIFOs hold a USB packet (`asicUsb`).
- `make lint`, `make asicSrcCheck`.
- `make asicSynth`: synthesis only (about a minute). Placement and routing do not run locally: LibreLane in podman cannot
  read its mounts with SELinux enforcing. Use the synth workflow.
- To analyse congestion from a failed run: download the `GDS_logs` (gds) or `synth_logs` (synth) artifact; the placed
  DEF is in `runs/wokwi/*-openroad-resizertimingpostcts/`.

## Notes

- `gdsRef`'s gds run takes about 2 h 40 min; its `gl_test` about 8 min (3 cocotb tests at 30 MHz).
- A push cancels the in-progress gds run on the same branch (`concurrency` in `.github/workflows/gds.yaml`).
- The 30 MHz timing is signed off on both `gdsRef` and the SRAM build (+4.25 ns in the slow corner). The precheck runs only in manual (`workflow_dispatch`) gds runs and takes about 10 min after gds.
