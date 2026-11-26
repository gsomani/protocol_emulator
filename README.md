![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# Tiny Tapeout Verilog Project Template

- [Read the documentation for project](docs/info.md)

## Set up your Verilog project

1. Add your Verilog files to the `src` folder.
2. Edit the [info.yaml](info.yaml) and update information about your project, paying special attention to the `source_files` and `top_module` properties. If you are upgrading an existing Tiny Tapeout project, check out our [online info.yaml migration tool](https://tinytapeout.github.io/tt-yaml-upgrade-tool/).
3. Edit [docs/info.md](docs/info.md) and add a description of your project.
4. Adapt the testbench to your design. See [test/README.md](test/README.md) for more information.

The GitHub action will automatically build the ASIC files using [LibreLane](https://www.zerotoasiccourse.com/terminology/librelane/).

## Enable GitHub actions to build the results page

- [Enabling GitHub Pages](https://tinytapeout.com/faq/#my-github-action-is-failing-on-the-pages-part)

## Resources

- [Build your design locally](https://www.tinytapeout.com/guides/local-hardening/)

## FPGA build (Tang Primer 20K Dock) and Pico

One PIO source runs on both targets: the Pico executes it natively, and the
FPGA design loads the same assembled instructions into `PioProgramRom`.

```
Pico/src/PioPrograms/*.pio  --Tools/PioToHex-->  Build/Program.hex + .vh  --> Fpga/PioProgramRom.v
        |                                                                      (yosys / nextpnr / gowin_pack)
        +--> Pico firmware (embassy pio_file!)
```

| Command | Action |
|---|---|
| `make` | synth + place&route + bitstream: `Build/FpgaTop.fs` |
| `make prog` / `make flash` | load to SRAM / write to flash (openFPGALoader) |
| `make pioHex` | assemble the `.pio` program only |
| `make picoBuild` / `make picoFlash` | build / flash the Pico firmware (`Pico/`) |

Tune on the command line: `pioProgram=`, `pioName=`, `src=` (list of Verilog
files), `top=`, `FREQ_MHZ=`, `DEVICE=`/`FAMILY=`/`BOARD=` (see `Fpga.mk`).
Pins live in `Fpga/FpgaTop.cst`; the full board pin list is `TangPrimer20KDock.cst`.
Needs yosys, nextpnr-himbaechel (gowin), gowin_pack, openFPGALoader and Rust.
