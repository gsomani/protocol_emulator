![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg) ![](../../workflows/formal/badge.svg) ![](../../workflows/synth/badge.svg) ![](../../workflows/site/badge.svg)

# PIO protocol emulator

One PIO source (`Pico/src/PioPrograms/*.pio`) runs on a Raspberry Pi Pico 2, on a Tang Primer 20K Dock FPGA and
on a Tiny Tapeout ASIC. `src/Pio/PioEngine.sv` implements the PIO state machine in SystemVerilog. The design is
two engines that are programmed over a UART (`src/Pio/PioLoadCore.sv`), so any `.pio` program can be loaded and run.

Needs an oss-cad-suite (`OSS_CAD_SUITE`, default `~/oss-cad-suite`), Rust and, for the Pico, picotool.

## FPGA and Pico

```sh
make sim                               # simulate: ISA tests, UART loopback, the host link
make                                   # bitstream -> Build/ChipFpgaTop.fs (the chip itself on the Dock)
make prog                              # load to FPGA SRAM   (make flash: persistent)
make picoBuild BIN=PioUartPartner      # Pico firmware       (make picoFlash to flash)
make pioHex                            # assemble the .pio programs only
```

To link a Pico to the FPGA, see [the one wiring for the Pico tests](docs/Site/HardwareTests.md#hwWiring); the full hardware
test plan (wiring, expected results) is [docs/Site/HardwareTests.md](docs/Site/HardwareTests.md).

### Host tools

The tools in `Tools/` send frames over the board's USB serial port: `PioLoad.py` loads any assembled `.pio` program, and
`PioSpi.py`, `PioI2c.py`, `PioPs2.py`, `PioSwd.py`, `PioJtag.py`, `PioUart.py` and `PioUsb.py` also run their protocol.
What each does and what it was checked against: [host tools](docs/Site/HostTools.md), [PIO programs](docs/Site/PioPrograms.md)
and [hardware tests](docs/Site/HardwareTests.md).

## Formal verification

```sh
make formal           # SymbiYosys proofs of Formal/*.sby, 40 tasks (a few minutes; the formal workflow runs it on every push)
make formalEthernet   # the 10BASE-T PHY's round trip at 120 and 60 MHz, with the cover and the equivalence it needs: 4 tasks, up to about 20 minutes each (one parallel job of the workflow each)
make gdsNetlist       # fetch the tt_submission artifact of the latest successful gds run into Build/Gds/
make formalNetlist    # equivalence: that run's src/*.sv against its routed gate-level netlist (EQY)
make asicSynth        # the gds workflow's flow up to synthesis, locally (~1 minute; same LibreLane as CI, no container)
make formalSynth      # equivalence: the current src/*.sv against that synthesised netlist, without a GDS run
```

What each checker proves, its assumptions, the slow tasks left out of `make formal` and the bugs the proofs found:
[formal proofs](docs/Site/Formal.md).

## Tiny Tapeout ASIC

`tt_um_pioEmulator` (`src/PioAsicTop.sv`) is the same two-engine loader scaled for the Tiny Tapeout tiles of the IHP
SG13CMOS5L process. The shared design is in `src/` (Tiny Tapeout's folder; the FPGA build reads it too), the
FPGA-only top level and pads in `Fpga/`. Run `make asicSrc` after adding, removing or renaming a file of the ASIC design:
it rewrites `source_files` in `info.yaml`, the list the GDS workflow reads. The pins, clock, LibreLane settings, the `synth` and `gds`
workflows and the local checks (`make asicTest`, `make asicSynth`) are on [the ASIC section](docs/Site/TopLevel.md#asicTop)
of the documentation; `info.yaml` and `src/config.json` hold the values.

## Documentation

* [docs/Site/](docs/Site/Index.md): the documentation, as Markdown pages (readable here on GitHub): design, the engine,
  the protocol programs, the host link, the tests and [the hardware test plan](docs/Site/HardwareTests.md). `make docSite` builds
  them into a website, `Site/Index.html` (open it in a browser; collapsible walkthroughs and source for every module).
  The built pages are not committed: the `site` workflow builds them on every push, fails on a broken code snippet, link
  or value, and uploads the site as an artifact. The timing diagrams come from the simulation, `make timingFigures`
* [docs/info.md](docs/info.md): the Tiny Tapeout datasheet text
* [Pico/README.md](Pico/README.md): the Pico firmware
* [docs/Site/PioPrograms.md#uartTx](docs/Site/PioPrograms.md#uartTx),
  [#uartRx](docs/Site/PioPrograms.md#uartRx): cycle-by-cycle walkthroughs of the UART programs
