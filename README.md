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

## PIO on FPGA and Pico

One PIO source (`Pico/src/PioPrograms/*.pio`) runs on a Pico 2 and on a Tang
Primer 20K Dock FPGA, where `Fpga/PioEngine.v` implements the PIO state machine
in Verilog. The FPGA demo is a UART echo built from two engines running
`UartRx.pio` and `UartTx.pio`.

```sh
make sim                               # simulate: ISA tests, UART loopback, FPGA echo
make                                   # bitstream -> Build/FpgaTop.fs
make prog                              # load to FPGA SRAM   (make flash: persistent)
make picoBuild BIN=PioUartLoopback     # Pico firmware       (make picoFlash to flash)
make pioHex                            # assemble the .pio programs only
```

Needs an oss-cad-suite (`OSS_CAD_SUITE`, default `~/oss-cad-suite`), Rust and,
for the Pico, picotool.

Documentation:

* [docs/FpgaPioDesign.md](docs/FpgaPioDesign.md): full design, implementation,
  tests and how to run on hardware
* [Pico/README.md](Pico/README.md): the Pico firmware
* [Pico/Docs/PioUartExplained.md](Pico/Docs/PioUartExplained.md),
  [Pico/Docs/PioUartRxExplained.md](Pico/Docs/PioUartRxExplained.md):
  cycle-by-cycle walkthroughs of the UART programs
