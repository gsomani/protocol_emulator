<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

This project runs PIO (the Raspberry Pi RP2040/RP2350 programmable I/O) programs
on an FPGA. `src/Pio/PioEngine.sv` is a SystemVerilog implementation of the PIO state
machine (all nine instructions, side-set, delay, wrap, fractional clock divider,
TX/RX FIFOs, autopush/autopull). The programs are ordinary `.pio` files that also
run unmodified on a Pico; both builds assemble the same source.

The included programs are an 8N1 UART transmitter and receiver, plus SPI, I2C, PS/2, SWD, JTAG and USB low-speed host programs (loaded over the UART; see `docs/Site/PioPrograms.md` and `docs/Site/HostLink.md`). The FPGA top
level has two engines that are programmed over the serial line.

The Tiny Tapeout ASIC top level is `tt_um_pioEmulator` (`src/PioAsicTop.sv`), the same two-engine loader as the FPGA
with 64-word FIFOs in SRAM macros and a 30 MHz clock. Its SystemVerilog in `src/` is the same the FPGA build
reads; `make asicSrc` keeps `source_files` in `info.yaml` in step.

Pins: `ui[0]` UART RX and `uo[0]` UART TX (3 Mbaud 8N1); `uo[1]` a program is running, `uo[2]` the last frame was
rejected, `uo[3]` UART framing error seen, `uo[4]` serial activity; `uio[7:0]` are PIO pins 0 to 7. Frames and
settings are those of `Tools/PioLoad.py` (`docs/Site/HostLink.md`); a data frame holds at most 64 words, as on the FPGA.

Full design, implementation and test description: the pages in [docs/Site](Site/Index.md).

## How to test

Simulation (no hardware): `make sim`. It runs an instruction-set testbench, an
autopush/autopull test, UART TX/RX loopback at two clock dividers, a framing
error test, and the UART host link testbenches.

On a Tang Primer 20K Dock: `make prog`, then load a program with `Tools/PioLoad.py`. A Pico can be wired to PMOD J5 for
Pico-to-FPGA tests; see the hardware test plan in [Site/HardwareTests.md](Site/HardwareTests.md).

## External hardware

None for the FPGA beyond the Tang Primer 20K Dock's built-in USB-UART
bridge. To link a Pico, see [the one wiring for the Pico tests](Site/HardwareTests.md#hwWiring)
(3.3 V logic; J5 pins 1-2 are +3V3 outputs, leave them unconnected).
The Pico-only UART test (`PioUartVsHwUart`) needs two jumper wires.
