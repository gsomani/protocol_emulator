![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg) ![](../../workflows/formal/badge.svg) ![](../../workflows/synth/badge.svg) ![](../../workflows/site/badge.svg)

# PIO protocol emulator

One PIO source (`Pico/src/PioPrograms/*.pio`) runs on a Raspberry Pi Pico 2, on a Tang Primer 20K Dock FPGA and
on a Tiny Tapeout ASIC. `Fpga/Pio/PioEngine.sv` implements the PIO state machine in SystemVerilog. The design is
two engines that are programmed over a UART (`Fpga/PioLoadCore.sv`), so any `.pio` program can be loaded and run.

Needs an oss-cad-suite (`OSS_CAD_SUITE`, default `~/oss-cad-suite`), Rust and, for the Pico, picotool.

## FPGA and Pico

```sh
make sim                               # simulate: ISA tests, UART loopback, the host link
make                                   # bitstream -> Build/PioLoadTop.fs
make prog                              # load to FPGA SRAM   (make flash: persistent)
make picoBuild BIN=PioUartPartner      # Pico firmware       (make picoFlash to flash)
make pioHex                            # assemble the .pio programs only
```

To link a Pico to the FPGA, see [the one wiring for the Pico tests](docs/Site/HardwareTests.md#hwWiring); the full hardware
test plan (wiring, expected results) is [docs/Site/HardwareTests.md](docs/Site/HardwareTests.md).

### Host tools

All send frames over the board's USB serial port (`Tools/PioLoad.py` loads a program, the others also run the protocol).
The Section column links to the documentation pages in `docs/Site/`.

| Tool | Protocol | Section | Checked against |
|---|---|---|---|
| `PioLoad.py` | loads any assembled `.pio` program | [HostTools](docs/Site/HostTools.md#pioLoad) | simulation |
| `PioSpi.py` | SPI | [HostTools](docs/Site/HostTools.md#pioSpi) | board loopback (T4) |
| `PioI2c.py` | I2C master (`I2c.pio`) | [I2C](docs/Site/PioPrograms.md#i2c) | slave model; the Pico as an I2C slave (`I2cSlaveRegisters.rs`) |
| `PioPs2.py` | PS/2 host (`Ps2.pio`) | [PS/2](docs/Site/PioPrograms.md#ps2) | keyboard model; the Pico as a keyboard (`Ps2Device.rs`, T7) |
| `PioSwd.py` | SWD master (`Swd.pio`) | [SWD](docs/Site/PioPrograms.md#swd) | debug-port model; the Pico's own debug port (T8); an SWD target the Pico emulates with PIO (T10) |
| `PioJtag.py` | JTAG master (`Jtag.pio`) | [JTAG](docs/Site/PioPrograms.md#jtag) | TAP model; an Arduino Due (`JtagDueCheck.py`) or a TAP the Pico emulates with PIO (T9) |
| `PioUart.py` | UART receiver and transmitter | | the Pico, both directions (`UartPicoCheck.py`) |
| `PioUsb.py` | USB low-speed host (`UsbHost.pio`) | [USB](docs/Site/PioPrograms.md#usb) | device model; a low-speed device the Pico emulates with PIO (T11) |

## Formal verification

```sh
make formal           # SymbiYosys proofs of Formal/*.sby, 35 tasks (about 5 minutes; the formal workflow runs it on every push)
make formalSrc        # equivalence: Fpga/*.sv against src/*.v, the sv2v output (EQY, about 45 minutes)
make gdsNetlist       # fetch the tt_submission artifact of the latest successful gds run into Build/Gds/
make formalNetlist    # equivalence: that run's src/*.v against its routed gate-level netlist (EQY)
make asicSynth        # the gds workflow's flow up to synthesis, locally (~1 minute; same LibreLane as CI, no container)
make formalSynth      # equivalence: the current src/*.v against that synthesised netlist, without a GDS run
```

The checkers read the SystemVerilog with the oss-cad-suite's yosys-slang frontend (`read_slang`), which takes the
interfaces as they are and lets a checker read the design's internal signals by hierarchical reference, so nothing in
`Fpga/` is formal-only. `prove` tasks are unbounded (k-induction: the checker states the invariants that make it go
through); `bmc` tasks are bounded; `cover` tasks show the interesting cases are reachable, so the proofs are not vacuous.

| Checker | What is proved |
|---------|----------------|
| `PioFifo` | `PioFifo` against a reference model: occupancy and full/empty always match, and an arbitrary tracked word comes out in order with its data (bypass, look-ahead read, pointer wrap). Unbounded at depths 4 and 8 and in the block-RAM branch; bounded at 2, 4, 8 |
| `PioClockDivider` | `tick` equals a phase-accumulator reference (the k-th tick `k * int + floor((k - 1) * frac / 256)` clocks after enable) on every clock, for every setting from 1 to 65535.996; unbounded |
| `PioExecute` | the instruction set: `PioExecute` with its two `PioPinUpdate` against `Formal/PioIsaSpec.sv`, a reference written from the RP2040/RP2350 datasheets and the documented differences (raw encodings, bit loops). One step from any state, any instruction and any setting, so a complete proof for every program; also that the state invariants it assumes (counts up to 32, an IRQ wait belongs to its instruction) are kept. One task per opcode, IRQ/WAIT as state machine 1, and the clocks without a tick |
| `PioProgSram` | a `PioBlock` with the program in flops (FPGA) against one with it in the IHP SRAM macro (ASIC, registered read): pins, FIFO ports and IRQ flags equal on every clock; unbounded. Uses the vendor model with `FUNCTIONAL`, copied by `make formal` to `Build/Formal/Sram/` without `` `celldefine `` |
| `HostLink` | `FrameParser` against a model of the frame format (every event, index, byte, status and time-out); `ProgramLoader` writes the settings and the program only while the engine is stopped, never in the clock before it starts, and every byte where it belongs; `DataPush` pushes a frame whole or not at all, one `done` per frame with the right status, never into a full FIFO, the frame's words in order; unbounded |
| `HostTx` | `HostResponder` against a reader of the frames it sends, for any byte sink (free `ready`): only whole frames (A5 5A type len payload checksum, the right types and lengths, a correct checksum); each acknowledgement sent once with its status and engine; each engine's RX words sent in FIFO order, once, unchanged, a FIFO popped only for the word about to go out; a waiting acknowledgement is the next frame; data alternates between the engines when both have words; a byte on offer stays until taken. Unbounded (2 and 4 words per frame). `HostUartTx`: the line is the 8N1 waveform of each byte taken, `ready` exactly when idle; unbounded at the ASIC's 43 clocks per bit and at 2 and 3 |

Assumptions, stated in each checker: the settings are valid (side-set count up to 5, at least 1 when optional; SET count
up to 5, OUT count up to 32, STATUS source 0 to 2) and held while the engine runs; the program is written only while it
is stopped; host bytes arrive at least 2 clocks apart (the UART gives hundreds); a new acknowledgement is requested only
when none is waiting (the host waits for each one; `HostResponder` holds one while another frame goes out). The scaled-down parameters are in the
checkers (FIFO depths 2 to 8, time-out of 5 clocks, 2 words per data frame); a load frame keeps its 43 setting bytes.

Two slow bounded tasks are not in `make formal`: `PioProgSram` `bmc` (20 clocks, about 35 minutes) and `HostLink` `deep`
(70 clocks with back-to-back bytes, a whole load frame and then data frames, about 20 minutes). Both pass; run one with
`make Build/Formal/Sram/RM_IHPSG13_1P_64x16_c2.v Build/Formal/Sram/RM_IHPSG13_1P_core_behavioral.v` and then
`cd Formal && sby -f -d ../Build/Formal/PioProgSram_bmc PioProgSram.sby bmc`.

The two equivalence checks (EQY) chain the SystemVerilog to the chip: `Formal/AsicSrc.eqy` proves `src/` (what the GDS
flow reads) equivalent to `Fpga/`, and `Formal/AsicNetlist.eqy` proves the routed netlist of a GDS run equivalent to that
run's `src/`, with the cells' logic read from the PDK's Liberty file (the layout against the netlist is the flow's LVS).
Both match every flip-flop by name, so a pass is unbounded. Synthesis re-encodes two state machines one-hot
(`core.responder.state`, `core.uart.state`); the `[recode]` sections map them back, from the table in the synthesis log,
and on the RTL side the codes those machines never take are don't-care (`Formal/FsmStateSanitize.v`).
The netlist is only as recent as the last GDS run: after a change under `src/` is pushed and the `gds` workflow has
finished, run `make gdsNetlist formalNetlist`. For a quicker check, `make asicSynth formalSynth` synthesises the current `src/` locally
the way the workflow does (`Tools/AsicSynth.sh`: Python 3.11, tt-support-tools `main`, LibreLane `3.1.0rc1`) and checks
that netlist; it covers synthesis only, not the buffers and resizing of place and route. Locally the script takes yosys
0.71 from PyPI (`pyosys`, the version in LibreLane's container image) and the PDK installed in `~/.ciel`, so nothing big
is downloaded; the netlist is close to CI's but not identical. The `synth` workflow runs the same script on every push
with LibreLane's container image and the PDK version it pins (`LIBRELANE_DOCKERIZED=1`), as the `gds` workflow does, and
carries on through floorplan, PDN, global placement, the resizer's repair and detailed placement
(`LIBRELANE_TO=OpenROAD.DetailedPlacement`, a few minutes more), so a design that no longer fits the tile fails on push
rather than hours into a GDS run. It uploads the synthesised netlist as the `synth_netlist` artifact, with the placement's
metrics (utilisation, setup slack after global placement) in `tt_submission/stats/metrics.json` and the run's summary.
The cocotb tests in `test/` then run on that netlist at gate level (`GATES=yes`, the PDK's cell models, the iverilog build
the `gds` workflow's `gl_test` uses), with the results and waveform in the `synth_gl_test_results` artifact: the gate-level
X behaviour shows up in minutes rather than after a GDS run. If a step after synthesis fails (placement, say), the
netlist is still uploaded and tested, and the workflow fails with LibreLane's status. CTS, routing, signoff and the GDS
itself stay with the `gds` workflow.

The `gds` workflow runs on every push too (about three hours; a newer push cancels the run in progress on the same branch,
but never one started by hand). Its `precheck` job (DRC, about four to five hours) runs only when the workflow is started
by hand. Two settings in `src/config.json` came out of these runs: `EXTRA_EXCLUDED_CELLS` keeps the IO pad cells
(`sg13cmos5l_IOPad*`) out of synthesis and place and route, since LibreLane hands the pad library to synthesis and ABC
used pad cells as buffers, which placement then could not place (GRT-0010); and the resizer's hold slack margins are
0.2 ns (placement) and 0.1 ns (global routing), which cleared two hold violations at the fast corner.

Found by these proofs and fixed: the clock divider's long period wrapped to one clock at `clkDivInt` 65535 with a
fraction (`divPeriod` is now 17 bits); an `out exec` / `mov exec` applied its own delay before the executed instruction
(silicon ignores it); and an EXEC'd instruction that was itself an EXEC lost the instruction it passed on. Not changed:
a side-set count of 6 or 7 in a load frame (or 0 with the optional bit) makes `PioDecode` select a bit that does not
exist, so side-set is undefined; the loader does not check that byte (the host tools never send such a value).

## Tiny Tapeout ASIC

`tt_um_pioEmulator` (`Fpga/PioAsicTop.sv`) is the same two-engine loader scaled for 8x4 tiles of the IHP SG13CMOS5L
process (5 MHz clock, 4-word FIFOs). Pins: `ui[0]` UART RX and `uo[0]` UART TX (115200 8N1), `uo[1]` a program is
running, `uo[2]` last frame rejected, `uo[3]` UART framing error seen, `uo[4]` serial activity, `uio[7:0]` PIO pins 0 to 7.

```sh
make asicSrc          # sv2v: Fpga/*.sv -> src/*.v (generated, never edit), and source_files in info.yaml
make Build/Verilator/PioAsicTb/VPioAsicTb && Build/Verilator/PioAsicTb/VPioAsicTb   # the local testbench (part of make loaderSim)
make asicTest         # the cocotb test of the Tiny Tapeout CI (test/test.py; Python 3.11 and cocotb in Build/AsicTest/venv)
```

Run `make asicSrc` after changing anything under `Fpga/`: `src/` is what the GDS workflow reads. The hardening runs
in GitHub Actions (workflow `gds`, on every push; its DRC `precheck` only when started by hand); [Tiny Tapeout's guide](https://www.tinytapeout.com/guides/local-hardening/)
describes a local run.

## Documentation

* [Site/Index.html](Site/Index.html): the documentation website (open it in a browser; collapsible walkthroughs and source for
  every module; its pages are written in Markdown in [docs/Site/](docs/Site/Index.md) and `make docSite` builds them into `Site/` (the `site` workflow
  fails on push when the committed `Site/` is stale; `make docSiteCheck` runs the same check locally);
  the timing diagrams come from the simulation, `make timingFigures`)
* [docs/info.md](docs/info.md): the Tiny Tapeout datasheet text
* [docs/Site/](docs/Site/Index.md): the same pages as Markdown (readable here on GitHub): design, the engine, the protocol
  programs, the host link, the tests and [the hardware test plan](docs/Site/HardwareTests.md)
* [Pico/README.md](Pico/README.md): the Pico firmware
* [Pico/Docs/PioUartExplained.md](Pico/Docs/PioUartExplained.md),
  [Pico/Docs/PioUartRxExplained.md](Pico/Docs/PioUartRxExplained.md): cycle-by-cycle walkthroughs of the UART programs
