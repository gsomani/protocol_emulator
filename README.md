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
Primer 20K Dock FPGA, where `Fpga/Pio/PioEngine.sv` implements the PIO state machine
in SystemVerilog. The FPGA demo is a UART echo built from two engines running
`UartRx.pio` and `UartTx.pio`.

```sh
make sim                               # simulate: ISA tests, UART loopback, FPGA echo
make                                   # bitstream -> Build/FpgaTop.fs
make prog                              # load to FPGA SRAM   (make flash: persistent)
make picoBuild BIN=PioUartLoopback     # Pico firmware       (make picoFlash to flash)
make pioHex                            # assemble the .pio programs only
```

To link a Pico to the FPGA: GP2 -> PMOD J5 pin 5, J5 pin 6 -> GP3, GND to J5 pin 3,
then flash `PioUartLoopback` (PIO on both) or `HwUartFpgaLink` (Pico hardware UART
against the FPGA's PIO UART); the result is printed once a second on the Pico's USB
serial port (`/dev/ttyACM0`).
`Tools/PioLoad.py` loads an assembled `.pio` program into the FPGA over the USB serial
port, and `Tools/PioSpi.py` sends data through it (sections 6.6-6.7 of
`docs/FpgaPioDesign.md`; `make loadTop` builds the bitstream; verified in simulation
and on the board with the T7 SPI loopback).
`Tools/PioI2c.py` does the same for the I2C master program (`I2c.pio`, section 6.8;
verified in simulation against a slave model and on the board against the Pico as an I2C slave, `Pico/src/bin/I2cSlaveRegisters.rs`).
`Tools/PioPs2.py` is a PS/2 host on the FPGA (`Ps2.pio`, section 6.9; verified in simulation against a keyboard model; the Pico emulates a keyboard with `Pico/src/bin/Ps2Device.rs` for the board test T10).
`Tools/PioSwd.py` is an SWD (Serial Wire Debug) master on the FPGA (`Swd.pio`, section 6.10 of `docs/PioEngine.md`; verified in simulation against a multidrop debug-port model; the board test T11 reads the Pico's own debug port, T13 an SWD target that the Pico emulates with PIO, `Pico/src/bin/SwdTargetPio.rs`).
`Tools/PioJtag.py` is a JTAG master on the FPGA (`Jtag.pio`, section 6.11 of `docs/PioEngine.md`; verified in simulation against a TAP model; the board test T12 reads an Arduino Due's JTAG debug port (`Tools/JtagDueCheck.py`) or a TAP that the Pico emulates with PIO, `Pico/src/bin/JtagTapPio.rs`).
`Tools/PioUart.py` runs the UART programs on the loadable engine (a receiver, then a transmitter, `Tools/UartPicoCheck.py` checks both directions against the Pico on the same bitstream as the other protocols).
`Tools/PioUsb.py` is a USB low-speed host on the FPGA (`UsbHost.pio`, section 6.12 of `docs/PioEngine.md`; verified in simulation against a device model; the board test T14 enumerates a low-speed device that the Pico emulates with PIO, `Pico/src/bin/UsbDevicePio.rs`).
`Tools/SerialTest.py` tests the FPGA from a laptop. The full hardware test plan
(six tests, wiring, expected results) is section 10, `docs/HardwareTests.md`.

Needs an oss-cad-suite (`OSS_CAD_SUITE`, default `~/oss-cad-suite`), Rust and,
for the Pico, picotool.

Documentation:

* [Site/Index.html](Site/Index.html): the documentation website (open it in a browser;
  collapsible walkthroughs and source for every module; `make docSite` rebuilds it; the timing diagrams come from the simulation, `make timingFigures`)
* [docs/FpgaPioDesign.md](docs/FpgaPioDesign.md): full design, implementation,
  tests; the engine ([docs/PioEngine.md](docs/PioEngine.md)) and the hardware test plan ([docs/HardwareTests.md](docs/HardwareTests.md)) have their own files
* [Pico/README.md](Pico/README.md): the Pico firmware
* [Pico/Docs/PioUartExplained.md](Pico/Docs/PioUartExplained.md),
  [Pico/Docs/PioUartRxExplained.md](Pico/Docs/PioUartRxExplained.md):
  cycle-by-cycle walkthroughs of the UART programs
