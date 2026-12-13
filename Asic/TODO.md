# ASIC: getting the SRAM build through routing

Status on 2026-12-13.

## Where things stand

| Branch | Design | CI |
|---|---|---|
| `cmos5l` | SRAM macros: 2 program memories (`RM_IHPSG13_1P_64x16_c2`) and 2 TX FIFOs (`RM_IHPSG13_2P_64x32_c2`, 64 words); RX FIFOs 16 words of flops; 64-word frames; USB runs on the chip | **gds and synth fail** at global routing (GRT-0116, congestion). Everything else passes |
| `gdsRef` | No macros (41a74cc's `src/config.json`), 4-word FIFOs and frames, 30 MHz. No USB (a USB packet needs 18 words) | **Everything passes**, including gds and gl_test. This is the reference GDS |

The two branches differ only in `src/PioAsicTop.sv` (the parameters) and `src/config.json` (the macro flow, placements and
PDN connections). Every test and tool fix is on both. **Do not merge `gdsRef` into `cmos5l`**: it would drop USB from the chip.

The goal is `cmos5l`, the SRAM build, passing gds: USB on the ASIC counts for the competition (deadline 2027-01-18).

## Why cmos5l fails

- Tiny Tapeout limits routing to Metal2-Metal4 (`RT_MAX_LAYER` Metal4; Metal1 is not routed), so **Metal3 is the only
  horizontal layer**. Global routing overflows almost entirely on Metal3 (25k of 27k overflowing cells); Metal4 is only
  23-33 % used.
- The macros block all routing layers where they sit: Metal3 capacity drops from 261k to 231k.
- Each TX FIFO macro has 64 data pins (`A_DIN`, `B_DOUT`) spread over its 703 µm width, so wires run sideways along the
  macro edge. The worst spot is the band under engine 1's TX FIFO (about x 775-1000 µm, y 575 µm), then the band
  above engine 0's macros (y 150-225 µm).

| Attempt | Overflowing cells |
|---|---|
| All 4 FIFOs in macros, macro rows 80 µm apart (ab922c4, failed later in detailed routing) | 14,734 |
| All 4 FIFOs in macros, engine 1's row at the top (57bb51c) | 47,901 |
| RX FIFOs back to flops, macros at the right (3a8ed8c), density 45 | 26,693 |
| Same, density 60 (b76afaa): wire -10 %, no change in Metal3 overflow | 27,684 |

So placement density is not the lever. The macro floorplan and pin wiring are.

## Next steps, in order

Each attempt: push to `cmos5l` and watch the **synth** workflow. It now runs to global routing (about 20 min), stops on
any overflow (`GRT_ALLOW_CONGESTION` 0), and its run summary shows the congestion table. No need to wait for gds.

1. **Cut the RX FIFOs from 16 to 8 words** (`RX_FIFO_DEPTH` in `src/PioAsicTop.sv`). A USB answer is 8 words and the
   ASIC testbenches pass at 8 (`make asicRxFifoDepth=8 loaderSim`). It saves about 1,000 flops in the congested bands.
   Cheap, but unlikely to clear 27k overflowing cells on its own.
2. **Try a narrower TX FIFO macro.** USB needs only 18 TX words. The PDK has `RM_IHPSG13_2P_64x22_c2` (22-bit words: fewer
   pins, likely narrower). Not checked yet: its size, and whether `PioFifo` can work with 22-bit words (probably not:
   the FIFO is 32 bits). Look at the other 2P sizes too: `ls ~/.ciel/ihp-sg13cmos5l/*/libs.ref/sg13cmos5l_sram/lef/`.
3. **Rework the macro floorplan** (`MACROS` in `src/config.json`). Ideas: both TX FIFOs in one row along one edge, so
   the logic gets one band free of macros; or put the macros' pin edges where the logic that uses them sits. Constraint:
   each macro's Metal4 supply columns must line up with the tile's Metal4 stripes that `Project.ExtendPowerStripes`
   runs the full height of the core, and macros cannot be rotated 90° for the same reason (`Asic/README.md`).
4. **Lower `GRT_ADJUSTMENT` from 0.3 to about 0.15** only together with the above. Raw Metal3 use is about 60 %, so
   global routing would likely pass, but detailed routing then gets the real problem (ab922c4 failed there).
5. Last resort: smaller TX FIFOs in flops. 32 words is the next power of two above 18 (`PioFifo` needs a power of two),
   and the estimate is about 950k µm² of cells, about 78 % of the core: very unlikely to route.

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
- The 30 MHz timing has only been signed off on `gdsRef`'s design. The SRAM build may need timing work once it routes.
