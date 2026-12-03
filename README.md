![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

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

To link a Pico to the FPGA, see the wiring in section 10.13 of `docs/HardwareTests.md`; the full hardware test plan
(wiring, expected results) is section 10.

### Host tools

All send frames over the board's USB serial port (`Tools/PioLoad.py` loads a program, the others also run the protocol).
Section numbers are in `docs/PioEngine.md` unless noted.

| Tool | Protocol | Section | Checked against |
|---|---|---|---|
| `PioLoad.py` | loads any assembled `.pio` program | `FpgaPioDesign.md` 6.6 | simulation |
| `PioSpi.py` | SPI | `FpgaPioDesign.md` 6.7 | board loopback (T4) |
| `PioI2c.py` | I2C master (`I2c.pio`) | 6.8 | slave model; the Pico as an I2C slave (`I2cSlaveRegisters.rs`) |
| `PioPs2.py` | PS/2 host (`Ps2.pio`) | 6.9 | keyboard model; the Pico as a keyboard (`Ps2Device.rs`, T7) |
| `PioSwd.py` | SWD master (`Swd.pio`) | 6.10 | debug-port model; the Pico's own debug port (T8); an SWD target the Pico emulates with PIO (T10) |
| `PioJtag.py` | JTAG master (`Jtag.pio`) | 6.11 | TAP model; an Arduino Due (`JtagDueCheck.py`) or a TAP the Pico emulates with PIO (T9) |
| `PioUart.py` | UART receiver and transmitter | | the Pico, both directions (`UartPicoCheck.py`) |
| `PioUsb.py` | USB low-speed host (`UsbHost.pio`) | 6.12 | device model; a low-speed device the Pico emulates with PIO (T11) |

## Formal verification

```sh
make formal           # SymbiYosys bounded model checks of Formal/*.sby (about 3 minutes); logs in Build/Formal/
```

`Formal/PioFifoFormal.sv` wraps `PioFifo` with free inputs and a reference model: occupancy and full/empty always match,
and an arbitrary tracked word comes out in order with its data (covers the bypass, the look-ahead read and the pointer
wrap). Tasks `d2`, `d4` (the ASIC depth), `d8` and `bram` (the block-RAM branch) check 16 clocks each; `cover` shows the
interesting cases (full, wrapped pointers, push and pop together, write into empty) are reachable, so the proofs are not
vacuous. These are bounded proofs, not unbounded ones.

## Tiny Tapeout ASIC

`tt_um_pioEmulator` (`Fpga/PioAsicTop.sv`) is the same two-engine loader scaled for 8x4 tiles of the IHP SG13CMOS5L
process (5 MHz clock, 4-word FIFOs). Pins: `ui[0]` UART RX and `uo[0]` UART TX (115200 8N1), `uo[1]` a program is
running, `uo[2]` last frame rejected, `uo[3]` UART framing error seen, `uo[4]` serial activity, `uio[7:0]` PIO pins 0 to 7.

```sh
make asicSrc          # sv2v: Fpga/*.sv -> src/*.v (generated, never edit), and source_files in info.yaml
make Build/Verilator/PioAsicTb/VPioAsicTb && Build/Verilator/PioAsicTb/VPioAsicTb   # the local testbench (part of make loaderSim)
make asicTest         # the cocotb test of the Tiny Tapeout CI (test/test.py; needs cocotb)
```

Run `make asicSrc` after changing anything under `Fpga/`: `src/` is what the GDS workflow reads. The hardening runs
in GitHub Actions (workflow `gds`, started by hand); [Tiny Tapeout's guide](https://www.tinytapeout.com/guides/local-hardening/)
describes a local run.

## Documentation

* [Site/Index.html](Site/Index.html): the documentation website (open it in a browser; collapsible walkthroughs and source for
  every module; `make docSite` rebuilds it; the timing diagrams come from the simulation, `make timingFigures`)
* [docs/info.md](docs/info.md): the Tiny Tapeout datasheet text
* [docs/FpgaPioDesign.md](docs/FpgaPioDesign.md): full design, implementation, tests
* [docs/PioEngine.md](docs/PioEngine.md): the engine and the protocol programs
* [docs/HardwareTests.md](docs/HardwareTests.md): the hardware test plan
* [Pico/README.md](Pico/README.md): the Pico firmware
* [Pico/Docs/PioUartExplained.md](Pico/Docs/PioUartExplained.md),
  [Pico/Docs/PioUartRxExplained.md](Pico/Docs/PioUartRxExplained.md): cycle-by-cycle walkthroughs of the UART programs
