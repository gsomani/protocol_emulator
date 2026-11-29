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
`Tools/PioSwd.py` is an SWD (Serial Wire Debug) master on the FPGA (`Swd.pio`, section 6.10 of `docs/PioEngine.md`; verified in simulation against a multidrop debug-port model; the board test T11 reads the Pico's own debug port).
`Tools/SerialTest.py` tests the FPGA from a laptop. The full hardware test plan
(six tests, wiring, expected results) is section 10, `docs/HardwareTests.md`.

### HDMI demos

The Dock's HDMI connector is driven straight from the FPGA (DVI-style, 640x480
at 60 Hz, no audio). The 27 MHz clock goes through a PLL to a 126 MHz serial clock
and a 25.2 MHz pixel clock; `Fpga/Hdmi/` holds the video timing, the TMDS encoder
and the HDMI transmitter shared by both demos.

```sh
make hdmiSim                           # simulate the video timing and TMDS encoder
make hdmiProg                          # colour bars, load to SRAM (hdmiFlash: persistent)
make hdmiTextSim                       # render one text frame to Build/TextFrame.ppm
make hdmiTextProg                      # UART text terminal, load to SRAM (hdmiTextFlash)
```

(`make hdmiBar` and `make hdmiText` only build `Build/HdmiBarTop.fs` and
`Build/HdmiTextTop.fs`.) Connect a monitor to the Dock's HDMI port first.

* **Colour bars** (`HdmiBarTop`): eight vertical bars (white, yellow, cyan, green,
  magenta, red, blue, black) to check that the monitor syncs. LED2 lights when the
  PLL is locked; key 2 restarts the video timing.
* **UART text terminal** (`HdmiTextTop`): an 80x30 text screen with an 8x16 font,
  green on black and a blinking block cursor. It runs the same PIO UART engines as
  the echo demo and shows every received byte as text, while still echoing it back.
  Open the board's USB-UART port at 115200 8N1 (the second `/dev/ttyUSB*` port),
  for example `python3 -m serial.tools.miniterm /dev/ttyUSB1 115200`, and what you
  type appears on the screen. Printable ASCII is drawn, CR and LF start a new line,
  backspace deletes, and the screen scrolls. A banner is drawn at start-up, and
  key 2 clears and restarts the screen. Bytes arriving on PMOD J5 are shown too, so
  with a Pico running `PioUartLoopback` the screen shows its test frames.

Only one FPGA design runs at a time: loading a demo replaces the UART echo
design, and `make prog` loads it back. The font table `Fpga/Hdmi/Font8x16.hex` was
generated from a Linux console font with `Tools/FontToHex.py`; check the font's
license before redistributing it.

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
