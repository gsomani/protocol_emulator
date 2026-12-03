<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

This project runs PIO (the Raspberry Pi RP2040/RP2350 programmable I/O) programs
on an FPGA. `Fpga/Pio/PioEngine.sv` is a SystemVerilog implementation of the PIO state
machine (all nine instructions, side-set, delay, wrap, fractional clock divider,
TX/RX FIFOs, autopush/autopull). The programs are ordinary `.pio` files that also
run unmodified on a Pico; both builds assemble the same source.

The included programs are an 8N1 UART transmitter and receiver, plus SPI, I2C, PS/2, SWD, JTAG and USB low-speed host programs (loaded over the UART; see `docs/PioEngine.md` sections 6.6-6.12). The FPGA top
level has two engines that are programmed over the serial line.

The Tiny Tapeout ASIC top level (`src/project.v`) is still the template stub;
the engine is not yet wrapped for the ASIC flow.

Full design, implementation and test description: [FpgaPioDesign.md](FpgaPioDesign.md).

## How to test

Simulation (no hardware): `make sim`. It runs an instruction-set testbench, an
autopush/autopull test, UART TX/RX loopback at two clock dividers, a framing
error test, and the UART host link testbenches.

On a Tang Primer 20K Dock: `make prog`, then load a program with `Tools/PioLoad.py`. A Pico can be wired to PMOD J5 for
Pico-to-FPGA tests; see the hardware test plan in [HardwareTests.md](HardwareTests.md).

## External hardware

None for the FPGA beyond the Tang Primer 20K Dock's built-in USB-UART
bridge. To link a Pico, see the wiring in section 10.16 of [HardwareTests.md](HardwareTests.md)
(3.3 V logic; J5 pins 1-2 are +3V3 outputs, leave them unconnected).
The Pico-only UART test (`PioUartVsHwUart`) needs two jumper wires.
