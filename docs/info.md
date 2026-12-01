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
level wires two engines into a UART echo: bytes received on the serial line are
sent straight back.

The Tiny Tapeout ASIC top level (`src/project.v`) is still the template stub;
the engine is not yet wrapped for the ASIC flow.

Full design, implementation and test description: [FpgaPioDesign.md](FpgaPioDesign.md).

## How to test

Simulation (no hardware): `make sim`. It runs an instruction-set testbench, an
autopush/autopull test, UART TX/RX loopback at two clock dividers, a framing
error test, and the full FPGA echo at 115200 baud.

On a Tang Primer 20K Dock: `make prog`, then `python3 Tools/SerialTest.py loop --port /dev/ttyUSB1`
(or open the board's USB serial port at 115200 8N1 and type); each character is
echoed back by PIO code running on the FPGA. A Pico can be wired to PMOD J5 for
Pico-to-FPGA tests; see the hardware test plan in [HardwareTests.md](HardwareTests.md).

## External hardware

None for the FPGA echo beyond the Tang Primer 20K Dock's built-in USB-UART
bridge. To link a Pico: Pico GP2 to PMOD J5 pin 5, J5 pin 6 to Pico GP3, and
ground to J5 pin 3 (3.3 V logic; J5 pins 1-2 are +3V3 outputs, leave them
unconnected). The Pico-only loopback test needs a jumper wire from GP2 to GP3.
