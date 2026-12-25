# ASIC: status, open items and how the SRAM build got through routing

Status on 2026-12-21: **the design is frozen; the submission is `cmos5l`, and every workflow passes on it** (see the badges in the README; `gds`
with the precheck and `gl_test`; netlist equivalence 3,087 of 3,087). The SRAM build got through routing on 2026-12-15
(`synthArea-fp-ant`, merged: the gds workflow, the gate-level test of the routed netlist (`gl_test`) and the Tiny Tapeout
precheck all passed, https://github.com/gsomani/protocol_emulator/actions/runs/49472308517). Since then the 10BASE-T PHY, the
60 MHz chip clock with the core on its half (`ClockHalf`), the 3 Mbaud host link and `joinRx` (with the Ethernet receiver that
checks the FCS on chip) went on. The precheck (Tiny Tapeout's submission checks) runs in every `gds` run since 2026-12-20.

## Open (2026-12-21)

1. Later, not this tapeout: `BAUD` is fixed at synthesis, now 3 Mbaud (10 core clocks a bit at 30 MHz). `ui_in[6:1]` are
   unused (`ui_in[7]` is the PHY strap), so two of them read at reset could pick the host link's rate (for example 3 Mbaud as
   today, or 1 or 0.115 Mbaud for a bridge that cannot do 3). Needs a new gds run.

The other open items of the chip (a floating `ui[7]`, the pad threshold and the demo board's clock accuracy) are in
`Fpga/Ethernet/TODO.md`, "Open tasks"; the remaining board tests are not planned and the frame size is settled (252 bytes kept).

## Done since the 2026-12-15 sign-off

- **`make formalNetlist` on the SRAM build (2026-12-21):** the routed netlist of `33b45cb` is equivalent to its
  RTL, all 3,087 partitions (1 h 24 min). The macros are black boxes on both sides, the responder ties are gone (64-word frames
  happen since joinRx), and four rules fit the partitions to the macros and to two netlist names (`docs/Site/Formal.md`,
  "From the SystemVerilog to the chip"; commit 7e90122). The chain from the RTL to the chip's cells is proved.
- **The final build `33b45cb` passes `gds`, the precheck and `gl_test` (2026-12-20); slow-corner `clk` 126.4 MHz and `clkHalf`
  33.5 MHz (11.7 % margin), worst hold slack 0.17 ns, DRC, LVS and antenna clear.**
- **The precheck passed on `d1fb541`, then the head of `cmos5l` (2026-12-20: `gds` 63 min, `precheck` 10 min, `gl_test` 2 min; the KLayout DRC with the PDK deck took 7 min 52 s).** All eight checks pass (KLayout pin label, PDK DRC deck, zero area, top macro
  name, forbidden layers, prBoundary, pins, Verilog syntax). It runs after `gds` on every push now (it was a manual job until 2026-12-20).
  The earlier pass was on the SRAM build alone (2026-12-15); this one has the PHY, the clocking and the 3 Mbaud link.
- The 10BASE-T PHY, the 60 MHz chip clock with the core on `clkHalf`, and the 3 Mbaud host link are on `cmos5l`; `gds` and the
  gate-level test pass on the merge (259cac5, below).
- `RUN_KLAYOUT_DRC` 1 / `RUN_MAGIC_DRC` 0 are in the part of `src/config.json` the template marks "DO NOT CHANGE". Reviewed
  2026-12-19: Magic's rules reject the IHP SRAM macros (76,906 errors, all inside them, 070edb1), the KLayout deck is the PDK's and
  the one the Tiny Tapeout precheck runs, and on the 259cac5 `gds` run "KLayout DRC errors clear", LVS "match uniquely", antenna
  and routing DRC clear. The precheck on the final `cmos5l` (first entry above) passed, which settles it for the shuttle.

## Where things stand

| Branch or tag | Design | CI |
|---|---|---|
| `cmos5l` (the only branch) | SRAM macros: 2 program memories (`RM_IHPSG13_1P_64x16_c2`) and 2 TX FIFOs (`RM_IHPSG13_2P_64x32_c2`, 64 words); RX FIFOs 16 words of flops, or 64 words when an engine joins its FIFOs (`joinRx`); 64-word frames to the chip and from it (16 from an engine that is not joined); USB runs on the chip; the 10BASE-T PHY (60 MHz chip clock, core on `clkHalf` at 30 MHz, `ui[7]` strap); host link 3 Mbaud | all seven workflows pass on `33b45cb`, `gds` with the precheck and `gl_test` (4 of 4, with the 10BASE-T loopback) |
| tag `cmos5lFallback` (`b8d07c3`, 2026-12-18) | The same SRAM build without the PHY: 30 MHz chip clock, host link before the 3 Mbaud change | Not re-run since the tag |

The old no-macro reference build (`gdsRef`: 4-word FIFOs and frames, no USB) no longer exists as a branch.
`cmos5l` ships (decided 2026-12-20, `Fpga/Ethernet/TODO.md`).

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

Sign-off of the final build, the `gds` run on `33b45cb` (2026-12-20; 259cac5 on 2026-12-19 gave 131.2 and 35.2 MHz, e28b103 137.3
and 33.5): no setup or hold violations in the three corners (worst setup slack 3.48 ns, hold 0.17 ns); the slow corner allows `clk`
126.4 MHz (60 needed) and `clkHalf` 33.5 MHz (30 needed, 11.7 % margin); KLayout DRC, routing DRC, LVS (matches uniquely) and antenna (0 nets after the repair) clear; max slew
and max capacitance warnings remain (35 and 9 at the slow corner). 344 PSM power-grid warnings (unconnected `VPWR` shapes on Metal4,
`VDDARRAY` of the 12 macro pins) are expected: the checker runs before the stripes are extended onto the SRAM columns
(`ERROR_ON_PDN_VIOLATIONS` 0, the comment in `src/config.json`); LVS and the IR-drop report are the checks of record.

## How to check a design locally

- `make sim`: the tool tests and all simulation testbenches (`make loaderSim` leaves out the tool and engine tests). The ASIC testbench settings come from `src/PioAsicTop.sv` (the `Makefile`'s
  `asicParam`); the USB ASIC testbenches only run when the FIFOs hold a USB packet (`asicUsb`).
- `make lint`, `make asicSrcCheck`.
- `make asicSynth`: synthesis only (about a minute). Placement and routing do not run locally: LibreLane in podman cannot
  read its mounts with SELinux enforcing. Use the synth workflow.
- To analyse congestion from a failed run: download the `GDS_logs` (gds) or `synth_logs` (synth) artifact; the placed
  DEF is in `runs/wokwi/*-openroad-resizertimingpostcts/`.

## Notes

- A `gds` run takes about 1 h 30 min on `cmos5l`; the `gl_test` job of the routed netlist about 2 minutes (the four cocotb tests in it about 2 minutes).
- A push cancels the in-progress gds run on the same branch (`concurrency` in `.github/workflows/gds.yaml`).
- Timing is signed off for the final build (60 MHz `clk`, 30 MHz `clkHalf`, `33b45cb`, above) and was for the SRAM build alone (+4.25 ns in the
  slow corner at 30 MHz). The precheck runs after `gds` in every run (it was manual until 2026-12-20) and takes about 10 min.
